# frozen_string_literal: true

require "tmpdir"

module Omnizip
  module Pipe
    # Stream-based compression for pipe operations
    #
    # Accepts any IO-like input source and writes compressed output
    # to any IO-like sink, using chunk-based processing to avoid
    # loading entire streams into memory.
    #
    # ZIP and TAR pipe compression stream through the engine's
    # `ZipStreamWriter` / `TarStreamWriter` (0.21.169): the input is
    # spilled to a temporary file in fixed chunks and the entry body is
    # copied straight into the archive, so Ruby memory is bounded by the
    # chunk size. 7z has no incremental engine writer: the input is
    # spilled to disk and handed to the engine's deterministic 7z writer
    # (one-shot fallback: the archive is materialized in memory).
    #
    # Without the native extension the pure-Ruby ZIP/TAR/7z writers run
    # as documented one-shot fallbacks.
    #
    # @example Compress stdin to stdout
    #   compressor = StreamCompressor.new($stdin, $stdout, :zip)
    #   compressor.compress
    #
    # @example Compress with custom chunk size
    #   compressor = StreamCompressor.new(
    #     input_file,
    #     output_file,
    #     :zip,
    #     chunk_size: 1024 * 1024  # 1MB chunks
    #   )
    #   compressor.compress
    class StreamCompressor
      # Default chunk size for reading input (64KB)
      DEFAULT_CHUNK_SIZE = 64 * 1024

      attr_reader :input, :output, :format, :options, :bytes_written

      # Initialize stream compressor
      #
      # @param input [IO] Input stream to compress
      # @param output [IO] Output stream for compressed data
      # @param format [Symbol] Archive format (:zip, :tar, :seven_zip)
      # @param compression [Symbol, nil] Compression algorithm
      # @param options [Hash] Compression options
      # @option options [String] :entry_name Name for entry (default: 'stream.dat')
      # @option options [Integer] :chunk_size Read buffer size
      # @option options [Integer] :level Compression level (1-9)
      # @option options [Integer] :mtime Override deterministic entry mtime
      # @option options [Proc] :progress Progress callback
      def initialize(input, output, format, compression: nil, **options)
        @input = input
        @output = output
        @format = format
        @compression = compression
        @options = options
        @chunk_size = options[:chunk_size] || DEFAULT_CHUNK_SIZE
        @bytes_read = 0
        @bytes_written = 0
        @progress_callback = options[:progress]
      end

      # Compress input stream to output stream
      #
      # Reads input in chunks and writes compressed output,
      # maintaining bounded memory usage for the streaming formats.
      #
      # @return [Integer] Total payload bytes written (input bytes for
      #   compression; kept for compatibility with the ZIP path)
      # @raise [ArgumentError] If format is unsupported
      def compress
        case @format
        when :zip
          compress_zip
        when :tar
          compress_tar
        when :seven_zip, :"7z"
          compress_7z
        else
          raise ArgumentError, "Unsupported format: #{@format}"
        end

        @bytes_written
      end

      private

      # Compress to ZIP format
      #
      # Native tier: spill input to a temp file in chunks, stream it
      # through `ZipStreamWriter` into a temp ZIP, then copy the archive
      # to the output IO in chunks. Pure-Ruby fallback: the existing
      # `Zip::OutputStream` (buffers the entry body).
      def compress_zip
        entry_name = @options[:entry_name] || "stream.dat"
        if native_writers?
          Dir.mktmpdir("omnizip_pipe_zip") do |tmp|
            input_path = File.join(tmp, "payload")
            archive_path = File.join(tmp, "stream.zip")
            spill_input(input_path)
            compression = (@compression || @options[:compression] || :deflate).to_s
            writer = Formats::Native::ZipStreamWriter.create(archive_path,
                                                             compression)
            writer.add_file(entry_name, input_path,
                            @options[:mtime] ? @options[:mtime].to_i : 0, 0)
            writer.finish
            copy_to_output(archive_path)
          end
          return
        end

        level = @options[:level]
        Omnizip::Zip::OutputStream.open(@output) do |zos|
          entry_options = {}
          entry_options[:level] = level if level
          entry_options[:compression] = @compression if @compression
          zos.put_next_entry(entry_name, **entry_options)
          stream_chunks(zos)
        end
      end

      # Compress to TAR format
      #
      # Native tier: spill input in chunks, stream through the engine's
      # `TarStreamWriter` (64 KiB copy buffer, no entry retained), copy
      # the temp archive to the output IO. Pure-Ruby fallback: the Ruby
      # `Tar::Writer` (one-shot entry read).
      def compress_tar
        entry_name = @options[:entry_name] || "stream.tar"
        Dir.mktmpdir("omnizip_pipe_tar") do |tmp|
          input_path = File.join(tmp, "payload")
          archive_path = File.join(tmp, "stream.tar")
          spill_input(input_path)
          if native_tar_writer?
            writer = Formats::Native::TarStreamWriter.create(archive_path)
            writer.add_file(entry_name, input_path,
                            @options[:mtime] ? @options[:mtime].to_i : 0, 0)
            writer.finish
          else
            Omnizip::Formats::Tar::Writer.create(archive_path) do |writer|
              writer.add(entry_name, input_path)
            end
          end
          copy_to_output(archive_path)
        end
      end

      # Compress to 7z format
      #
      # 7z has no incremental engine writer in 0.21.169: the input is
      # spilled to disk in fixed chunks and handed to the engine's
      # deterministic writer (or the Ruby 7z writer without the native
      # extension). Both materialize the archive in memory — the
      # documented one-shot fallback.
      def compress_7z
        entry_name = @options[:entry_name] || "stream.dat"
        Dir.mktmpdir("omnizip_pipe_7z") do |tmp|
          input_path = File.join(tmp, "payload")
          archive_path = File.join(tmp, "stream.7z")
          spill_input(input_path)
          method = (@compression || @options[:algorithm] || :lzma2).to_s
          method = "lzma2" if method == "seven_zip"
          if native_7z_writer?
            writer = Formats::Native::SevenZipWriter.create(archive_path,
                                                            method)
            writer.add_file(entry_name, input_path,
                            @options[:mtime] ? @options[:mtime].to_i : 0, 0)
            writer.finish
          else
            options = { algorithm: :lzma2, solid: true }
            options[:level] = @options[:level] if @options[:level]
            writer = Formats::SevenZip::Writer.new(archive_path, options)
            writer.add_file(input_path, entry_name)
            writer.write
          end
          copy_to_output(archive_path)
        end
      end

      # Copy the input stream into +path+ in chunks, updating progress.
      #
      # @param path [String] Destination path
      def spill_input(path)
        File.open(path, "wb") do |file|
          loop do
            chunk = @input.read(@chunk_size)
            break unless chunk

            file.write(chunk)
            @bytes_read += chunk.bytesize
            @bytes_written += chunk.bytesize
            @progress_callback&.call(@bytes_read, @bytes_written)
          end
        end
      rescue IOError, SystemCallError => e
        raise Omnizip::Error, "Stream compression failed: #{e.message}"
      end

      # Copy a completed temporary archive to the output stream.
      #
      # @param path [String] Archive path
      def copy_to_output(path)
        File.open(path, "rb") do |file|
          while (chunk = file.read(@chunk_size))
            @output.write(chunk)
          end
        end
      rescue IOError, SystemCallError => e
        raise Omnizip::Error, "Stream compression failed: #{e.message}"
      end

      # Stream raw payload bytes from input to output (pure-Ruby ZIP).
      #
      # @param output_stream [IO] Stream to write chunks to
      def stream_chunks(output_stream)
        loop do
          chunk = @input.read(@chunk_size)
          break unless chunk

          output_stream.write(chunk)
          @bytes_read += chunk.bytesize
          @bytes_written += chunk.bytesize

          # Call progress callback if provided
          @progress_callback&.call(@bytes_read, @bytes_written)
        end
      rescue IOError, SystemCallError => e
        raise Omnizip::Error, "Stream compression failed: #{e.message}"
      end

      def native_writers?
        Formats::Native.stream_writers_available?
      end

      def native_tar_writer?
        native_writers?
      end

      def native_7z_writer?
        Formats::Native.seven_zip_writer_available?
      end
    end
  end
end
