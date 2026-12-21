# frozen_string_literal: true

require "digest"
require "fileutils"

module Omnizip
  module Formats
    module InstallShield
      # Decompressor extracts files from an InstallShield cabinet set
      #
      # Files are streamed through Omnizip::Formats's MSZIP and LZX decompressors.
      # InstallShield's native compressed representation is a sequence of
      # length-prefixed DEFLATE chunks (exposed as compression type MSZIP);
      # ChunkedStream re-frames those chunks for Decompressors::MSZIP. LZX
      # chunk streams are accepted when the caller explicitly selects LZX.
      class Decompressor
        attr_reader :io_system

        # Sink that forwards bytes and computes an MD5 digest while streaming
        class DigestSink
          attr_reader :bytes_written, :digest

          # Initialize the sink
          #
          # @param forward [#write, nil] Optional downstream writer
          def initialize(forward = nil)
            @forward = forward
            @digest = Digest::MD5.new
            @bytes_written = 0
          end

          # Write bytes to the downstream writer and the digest
          #
          # @param data [String] Binary data
          # @return [Integer] Number of bytes written
          def write(data)
            @forward&.write(data)
            @digest.update(data)
            @bytes_written += data.bytesize
            data.bytesize
          end
        end

        # Initialize the decompressor
        #
        # @param io_system [System::IOSystem, nil] I/O system for reading/writing
        def initialize(io_system = nil)
          @io_system = io_system || System::IOSystem.new
        end

        # Open and parse an InstallShield header file
        #
        # @param path [String] Path to data1.hdr
        # @return [Models::InstallShieldCabinet]
        def open(path)
          Parser.new(@io_system).parse(path)
        end

        # Release resources held by a parsed cabinet
        #
        # Header parsing is fully in-memory, so there is nothing to release.
        #
        # @param _cabinet [Models::InstallShieldCabinet]
        def close(_cabinet); end

        # Extract one file to a path
        #
        # @param cabinet [Models::InstallShieldCabinet] Parsed cabinet
        # @param file [Models::InstallShieldFile] File to extract
        # @param output_path [String] Destination path
        # @param compression_type [Symbol, Integer, nil] Optional compression override
        # @return [Integer] Number of bytes written
        def extract_file(cabinet, file, output_path, compression_type: nil)
          raise ArgumentError, "Output path is required" unless output_path
          raise ArgumentError, "Output path is a directory: #{output_path}" if ::File.directory?(output_path)

          type = Compression.coerce(compression_type || file.compression_type)
          # allowed: native-tier attribute exposed by the Rust-backed parser model
          native = cabinet.respond_to?(:native_cabinet) ? cabinet.native_cabinet : nil
          if native && (compression_type.nil? || file.compressed?)
            begin
              result = if compression_type
                         native.extract_file_with(file.index, output_path, Compression.name(type))
                       else
                         native.extract_file(file.index, output_path)
                       end
              sync_v5_split_flag(cabinet, file)
              return result
            rescue RuntimeError
              # Fall through to the pure-Ruby extractor for error parity.
            end
          end
          parent = ::File.dirname(output_path)
          FileUtils.mkdir_p(parent) unless ::File.directory?(parent)

          handle = @io_system.open(output_path, Constants::MODE_WRITE)
          sink = DigestSink.new(handle)

          begin
            read_file_data(cabinet, file, sink, type)
          ensure
            handle.close
          end
        end

        # Extract every valid file into a directory
        #
        # @param cabinet [Models::InstallShieldCabinet] Parsed cabinet
        # @param output_dir [String] Destination directory
        # @param compression_type [Symbol, Integer, nil] Optional compression override
        # @return [Hash] Extraction statistics and failures
        def extract_all(cabinet, output_dir, compression_type: nil)
          raise ArgumentError, "Output directory is required" unless output_dir

          FileUtils.mkdir_p(output_dir)
          failures = []

          cabinet.files.each do |file|
            extract_file(
              cabinet,
              file,
              output_path_for(file, output_dir),
              compression_type: compression_type_for(file, compression_type),
            )
          rescue Omnizip::Formats::Error => e
            failures << { file: file, error: e }
          end

          {
            extracted: cabinet.files.size - failures.size,
            failed: failures.size,
            failures: failures,
          }
        end

        # Verify one file without writing it to disk
        #
        # @param cabinet [Models::InstallShieldCabinet] Parsed cabinet
        # @param file [Models::InstallShieldFile] File to verify
        # @param compression_type [Symbol, Integer, nil] Optional compression override
        # @return [Integer] Number of expanded bytes
        def test_file(cabinet, file, compression_type: nil)
          type = Compression.coerce(compression_type || file.compression_type)
          # allowed: native-tier attribute exposed by the Rust-backed parser model
          native = cabinet.respond_to?(:native_cabinet) ? cabinet.native_cabinet : nil
          if native && (compression_type.nil? || file.compressed?)
            begin
              result = if compression_type
                         native.test_file_with(file.index, Compression.name(type))
                       else
                         native.test_file(file.index)
                       end
              sync_v5_split_flag(cabinet, file)
              return result
            rescue RuntimeError
              # Fall through to the pure-Ruby verifier for error parity.
            end
          end
          sink = DigestSink.new
          read_file_data(cabinet, file, sink, type)
        end

        # Verify every valid file without writing to disk
        #
        # @param cabinet [Models::InstallShieldCabinet] Parsed cabinet
        # @return [Hash] Verification statistics and failures
        def test_all(cabinet)
          failures = []

          cabinet.files.each do |file|
            test_file(cabinet, file)
          rescue Omnizip::Formats::Error => e
            failures << { file: file, error: e }
          end

          {
            tested: cabinet.files.size - failures.size,
            failed: failures.size,
            failures: failures,
          }
        end

        private

        # Version-5 descriptors carry no split flag; the Ruby volume reader
        # infers it into the model. Run that inference for metadata parity
        # after the native engine has already performed the extraction.
        def sync_v5_split_flag(cabinet, file)
          return unless cabinet.major_version <= 5
          return if file.split?

          reader = VolumeReader.new(cabinet, file, @io_system)
          reader.close
        rescue StandardError
          nil
        end

        # Apply an explicit compression override only to compressed files
        #
        # A caller may request LZX (type 2) for a cabinet whose files were
        # compressed that way. Stored files cannot honour the request, so the
        # override is dropped for them.
        #
        # @param file [Models::InstallShieldFile] File to extract
        # @param requested [Symbol, Integer, nil] Caller-supplied compression type
        # @return [Symbol, Integer, nil] Compression type to use
        def compression_type_for(file, requested)
          return nil if requested.nil?
          return nil unless file.compressed?

          requested
        end

        # Stream one file's expanded bytes into a sink
        #
        # @param cabinet [Models::InstallShieldCabinet]
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        # @param type [Integer] Compression type
        # @return [Integer] Bytes written
        def read_file_data(cabinet, file, sink, type, seen = {})
          if file.linked?
            return read_linked_file(cabinet, file, sink, type, seen)
          end

          validate_file_for_extraction!(file, type)

          reader = VolumeReader.new(cabinet, file, @io_system)
          begin
            case type
            when Compression::STORED
              reader.each_bytes(file.expanded_size) { |chunk| sink.write(chunk) }
            when Compression::MSZIP
              inflate_mszip(reader, file, sink)
            when Compression::LZX
              inflate_lzx(reader, file, sink)
            else
              raise UnsupportedFormatError,
                    "Unsupported InstallShield compression type: #{type.inspect}"
            end

            validate_expanded_size!(file, sink)
            verify_md5!(cabinet, file, sink)
            sink.bytes_written
          ensure
            reader.close
          end
        end

        # Follow a link to another file entry's data
        #
        # @param cabinet [Models::InstallShieldCabinet]
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        # @param type [Integer] Compression type
        # @return [Integer] Bytes written
        def read_linked_file(cabinet, file, sink, type, seen)
          if seen[file.index]
            raise ParseError,
                  "InstallShield file link chain contains a cycle at index #{file.index}"
          end

          seen[file.index] = true
          index = file.link_previous
          unless index >= 0 && index < cabinet.raw_file_count
            raise ParseError,
                  "InstallShield file #{file.index} links to invalid file index #{index}"
          end

          target = cabinet.files.find { |candidate| candidate.index == index }
          unless target
            raise ParseError,
                  "InstallShield file #{file.index} links to missing file index #{index}"
          end

          read_file_data(cabinet, target, sink, type, seen)
        end

        # Decode an MSZIP (length-prefixed DEFLATE) chunk stream
        #
        # @param reader [VolumeReader]
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        def inflate_mszip(reader, file, sink)
          if file.compressed_size.zero?
            raise ParseError, "InstallShield file #{file.index} is marked compressed but has no data"
          end

          input = ChunkedStream.new(reader, file.compressed_size, prefix: true)
          decompressor = Decompressors::MSZIP.new(
            @io_system,
            input,
            sink,
            Omnizip::Formats.default_buffer_size,
          )

          begin
            decompressor.decompress(file.expanded_size)
          ensure
            decompressor.free
          end
        end

        # Decode an LZX chunk stream
        #
        # @param reader [VolumeReader]
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        def inflate_lzx(reader, file, sink)
          if file.compressed_size.zero?
            raise ParseError, "InstallShield file #{file.index} is marked compressed but has no data"
          end

          input = ChunkedStream.new(reader, file.compressed_size, prefix: false)
          decompressor = Decompressors::LZX.new(
            @io_system,
            input,
            sink,
            Omnizip::Formats.default_buffer_size,
            window_bits: 15,
            output_length: file.expanded_size,
          )

          begin
            decompressor.decompress(file.expanded_size)
          ensure
            decompressor.free
          end
        end

        # Validate compression flags before reading
        #
        # @param file [Models::InstallShieldFile]
        # @param type [Integer] Requested compression type
        def validate_file_for_extraction!(file, type)
          raise ParseError, "InstallShield file #{file.index} is marked invalid" unless file.valid?

          if file.compressed?
            if type == Compression::STORED
              raise UnsupportedFormatError,
                    "InstallShield file #{file.index} is marked compressed; " \
                    "stored extraction is not valid"
            end
          elsif type != Compression::STORED
            raise UnsupportedFormatError,
                  "InstallShield file #{file.index} is not compressed; " \
                  "compression type #{Compression.name(type)} cannot be applied"
          end
        end

        # Ensure the stream produced exactly the declared expanded size
        #
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        def validate_expanded_size!(file, sink)
          return if sink.bytes_written == file.expanded_size

          raise DecompressionError,
                "InstallShield file #{file.index} expanded to #{sink.bytes_written} " \
                "bytes, expected #{file.expanded_size}"
        end

        # Verify the MD5 digest for version-6+ files
        #
        # @param cabinet [Models::InstallShieldCabinet]
        # @param file [Models::InstallShieldFile]
        # @param sink [DigestSink]
        def verify_md5!(cabinet, file, sink)
          return if cabinet.major_version < 6
          return if file.md5.nil? || file.md5.bytesize != 16
          return if file.md5.each_byte.all?(&:zero?)

          unless sink.digest.digest == file.md5
            raise ChecksumError,
                  "MD5 checksum failure for InstallShield file #{file.index} (#{file.name})"
          end
        end

        # Build a safe output path for a file
        #
        # @param file [Models::InstallShieldFile]
        # @param output_dir [String] Destination directory
        # @return [String] Output path
        def output_path_for(file, output_dir)
          name = file.name.to_s
          if name.empty?
            raise ParseError, "InstallShield file #{file.index} has no name"
          end

          normalized = name.gsub("\\", "/")
          parts = normalized.split("/")
          unsafe = normalized.start_with?("/") ||
            parts.any?("..") ||
            normalized.match?(/\A[A-Za-z]:/)

          raise ParseError, "Unsafe InstallShield file name: #{name.inspect}" if unsafe

          ::File.join(output_dir, *parts)
        end
      end
    end
  end
end
