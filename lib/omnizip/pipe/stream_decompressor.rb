# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Omnizip
  module Pipe
    # Stream-based decompression for pipe operations
    #
    # Accepts compressed archive from any IO-like source and extracts
    # to directory or streams to output. Handles multi-file archives
    # and provides error recovery for corrupted streams.
    #
    # The input stream is spilled to a temporary file in fixed chunks
    # (never read whole) so entries can be addressed without holding the
    # archive in memory. Format handling:
    #
    # * ZIP — incremental `Formats::Zip::Reader#read_entry_stream` for
    #   STORE/DEFLATE entries; directory extraction uses the engine's
    #   `extract_to_dir_with_options` when the native extension is loaded.
    # * 7z — disk-spilled Ruby reader; a solid folder decodes as a unit
    #   (documented one-shot fallback).
    # * TAR, compressed TAR wrappers, single-file gzip/bzip2/zstd/xz —
    #   the engine's bounded-memory `extract_to_dir_with_options`
    #   (TAR.XZ is a bounded buffered fallback in the engine); pure-Ruby
    #   format readers are the fallback when the extension is absent.
    #
    # @example Decompress to directory
    #   decompressor = StreamDecompressor.new($stdin, output_dir: 'extracted/')
    #   decompressor.decompress
    #
    # @example Decompress to stdout
    #   decompressor = StreamDecompressor.new($stdin, output: $stdout)
    #   decompressor.decompress
    class StreamDecompressor
      # Default chunk size for streaming extraction (64KB)
      DEFAULT_CHUNK_SIZE = 64 * 1024

      # Entries emitted by Dir.glob with FNM_DOTMATCH that are not real files
      DOT_ENTRIES = [".", ".."].freeze

      # Wrapper formats whose payload is a single compressed stream
      INNER_FORMATS = {
        tar_gz: :gzip,
        tar_bz2: :bzip2,
        tar_zst: :zstd,
        tar_xz: :xz,
      }.freeze

      attr_reader :input, :output_dir, :output, :options, :bytes_written

      # Initialize stream decompressor
      #
      # @param input [IO] Input stream containing archive
      # @param output_dir [String, nil] Directory to extract to
      # @param output [IO, nil] Output stream (for single-file extraction)
      # @param options [Hash] Decompression options
      # @option options [Symbol] :format Archive format (auto-detected if nil)
      # @option options [Integer] :chunk_size Write buffer size
      # @option options [Integer] :buffer_size Engine copy buffer size for
      #   streaming extraction
      # @option options [String] :entry_name Entry to stream to +output+
      # @option options [Proc] :progress Progress callback
      # @option options [Boolean] :preserve_paths Preserve directory structure
      # @option options [Integer] :max_total_size Max decompressed bytes
      # @option options [Integer] :max_entry_size Max single-entry bytes
      # @option options [Integer] :max_entry_count Max entries
      # @option options [Integer] :max_ratio Max compression ratio
      def initialize(input, output_dir: nil, output: nil, **options)
        @input = input
        @output_dir = output_dir
        @output = output
        @options = options
        @chunk_size = options[:chunk_size] || DEFAULT_CHUNK_SIZE
        @bytes_written = 0
        @progress_callback = options[:progress]
        @format = options[:format]
        @entry_name = options[:entry_name]
        @source_name = options[:source_name]
        @password = options[:password]
        @buffer_size = options[:buffer_size]
        @preserve_paths = options.fetch(:preserve_paths, true)
      end

      # Decompress input stream
      #
      # Extracts archive to output directory or streams to output.
      # Returns hash of extracted files or bytes written.
      #
      # @return [Hash<String, Integer>, Integer] Files => bytes or total bytes
      # @raise [Omnizip::FormatError] If archive format is invalid
      def decompress
        if @output
          decompress_to_stream
        elsif @output_dir
          decompress_to_directory
        else
          raise ArgumentError,
                "Either output_dir or output must be specified"
        end
      end

      private

      # Decompress to output stream
      #
      # Extracts the requested (or first) non-directory entry to the
      # output stream. Useful for single-file archives or piping to stdout.
      #
      # @return [Integer] Bytes written to output
      def decompress_to_stream
        with_spilled_archive do |archive_path|
          format = resolved_format(archive_path)
          case format
          when :zip
            stream_zip_to_output(archive_path)
          when :seven_zip
            stream_7z_to_output(archive_path)
          when :unknown
            stream_buffer_to_output(archive_path)
          else
            stream_extracted_to_output(archive_path, format)
          end
        end

        @bytes_written
      rescue Omnizip::Error, Errno::ENOENT
        raise
      rescue StandardError => e
        raise Omnizip::Error,
              "Stream decompression failed: #{e.message}"
      end

      # Decompress to directory
      #
      # Extracts all entries to specified directory with directory
      # structure preservation.
      #
      # @return [Hash<String, Integer>] Filename => bytes mapping
      def decompress_to_directory
        FileUtils.mkdir_p(@output_dir)
        with_spilled_archive do |archive_path|
          format = resolved_format(archive_path)
          case format
          when :zip
            if native_extraction?
              extract_native_directory(archive_path)
            else
              extract_zip_directory_ruby(archive_path)
            end
          when :seven_zip
            extract_7z_directory(archive_path)
          when :unknown
            legacy_buffer_directory(archive_path)
          else
            if native_extraction?
              extract_native_directory(archive_path)
            else
              extract_ruby_directory(archive_path, format)
            end
          end
        end
      rescue Omnizip::Error, Errno::ENOENT
        raise
      rescue StandardError => e
        raise Omnizip::Error,
              "Directory extraction failed: #{e.message}"
      end

      # Spill the input IO to a temporary file in fixed chunks, then
      # yield its path. Never reads the whole input into memory.
      def with_spilled_archive
        Dir.mktmpdir("omnizip_pipe_in") do |tmp|
          path = File.join(tmp, spill_name)
          File.open(path, "wb") do |file|
            loop do
              chunk = @input.read(@chunk_size)
              break unless chunk

              file.write(chunk)
            end
          end
          yield path
        end
      rescue IOError, SystemCallError => e
        raise Omnizip::Error, "Stream decompression failed: #{e.message}"
      end

      def spill_name
        if @source_name
          base = File.basename(@source_name.to_s)
          return base unless base.empty?
        end
        base = "payload"
        ext = extension_for(@format)
        ext ? "#{base}#{ext}" : base
      end

      def extension_for(format)
        case Omnizip::Streaming.normalize_format(format)
        when :zip then ".zip"
        when :seven_zip then ".7z"
        when :tar then ".tar"
        when :tar_gz, :gzip then ".gz"
        when :tar_bz2, :bzip2 then ".bz2"
        when :tar_zst, :zstd then ".zst"
        when :tar_xz, :xz then ".xz"
        end
      end

      def resolved_format(archive_path)
        fmt = Omnizip::Streaming.normalize_format(@format)
        return fmt if fmt && fmt != :unknown

        Omnizip::Streaming.detect_path_format(archive_path)
      end

      # ---- ZIP ---------------------------------------------------------

      def select_zip_entry(entries)
        files = entries.reject(&:directory?)
        if @entry_name
          entry = files.find { |e| e.filename == @entry_name }
          raise Errno::ENOENT, "Entry not found: #{@entry_name}" unless entry

          entry
        else
          files.first
        end
      end

      def stream_zip_to_output(archive_path)
        reader = Omnizip::Formats::Zip::Reader.new(archive_path)
        entry = select_zip_entry(reader.entries)
        return 0 unless entry

        if entry.symlink?
          write_output_chunks(reader.read_entry(entry.filename).to_s,
                              entry.filename)
        else
          reader.read_entry_stream(entry.filename,
                                   chunk_size: @chunk_size) do |chunk|
            @output.write(chunk)
            @bytes_written += chunk.bytesize
            @progress_callback&.call(entry.filename, @bytes_written)
          end
        end
        @bytes_written
      end

      def extract_zip_directory_ruby(archive_path)
        reader = Omnizip::Formats::Zip::Reader.new(archive_path)
        extracted = {}
        reader.entries.each do |entry|
          name = entry.filename
          if entry.directory?
            if @preserve_paths
              dest, = destination_for(name)
              FileUtils.mkdir_p(dest)
            end
            next
          end

          dest, key = destination_for(name)
          FileUtils.mkdir_p(File.dirname(dest))
          bytes = 0
          if entry.symlink?
            data = reader.read_entry(name).to_s
            File.binwrite(dest, data)
            bytes = data.bytesize
            @bytes_written += bytes
            @progress_callback&.call(key, @bytes_written)
          else
            File.open(dest, "wb") do |file|
              reader.read_entry_stream(name, chunk_size: @chunk_size) do |chunk|
                file.write(chunk)
                bytes += chunk.bytesize
                @bytes_written += chunk.bytesize
                @progress_callback&.call(key, @bytes_written)
              end
            end
          end
          extracted[key] = bytes
        end
        extracted
      end

      # ---- 7z ----------------------------------------------------------

      def stream_7z_to_output(archive_path)
        reader = Omnizip::Formats::SevenZip::Reader.new(archive_path,
                                                        password: @password)
        reader.open
        entries = reader.entries.reject do |e|
          e.name.nil? || e.name.empty? || e.directory?
        end
        entry = if @entry_name
                  entries.find { |e| e.name == @entry_name }
                else
                  entries.first
                end
        if @entry_name && entry.nil?
          raise Errno::ENOENT, "Entry not found: #{@entry_name}"
        end
        return 0 unless entry

        File.open(archive_path, "rb") do |io|
          data = entry.has_stream? ? reader.extract_entry_data(io, entry) : "".b
          write_output_chunks(data, entry.name)
        end
        @bytes_written
      end

      def extract_7z_directory(archive_path)
        reader = Omnizip::Formats::SevenZip::Reader.new(archive_path,
                                                        password: @password)
        reader.open
        entries = reader.entries.reject { |e| e.name.nil? || e.name.empty? }
        extracted = {}
        File.open(archive_path, "rb") do |io|
          entries.each do |entry|
            if entry.directory?
              if @preserve_paths
                dest, = destination_for(entry.name)
                FileUtils.mkdir_p(dest)
              end
              next
            end

            dest, key = destination_for(entry.name)
            FileUtils.mkdir_p(File.dirname(dest))
            data = entry.has_stream? ? reader.extract_entry_data(io, entry) : "".b
            File.binwrite(dest, data)
            apply_mtime(dest, entry.mtime)
            bytes = data.bytesize
            @bytes_written += bytes
            @progress_callback&.call(key, @bytes_written)
            extracted[key] = bytes
          end
        end
        extracted
      end

      def apply_mtime(path, mtime)
        return unless mtime

        File.utime(mtime, mtime, path)
      rescue StandardError
        nil
      end

      # ---- engine streaming extraction ---------------------------------

      def native_extraction?
        Omnizip::Extraction::Native.stream_extract_available?
      end

      def call_native_extract(archive_path, output_dir)
        Omnizip::Extraction::Native.extract_to_dir(
          archive_path, output_dir,
          buffer_size: @buffer_size,
          max_total_size: @options[:max_total_size],
          max_entry_size: @options[:max_entry_size],
          max_entry_count: @options[:max_entry_count],
          max_ratio: @options[:max_ratio]
        )
      end

      def extract_native_directory(archive_path)
        Dir.mktmpdir("omnizip_pipe_out") do |stage|
          call_native_extract(archive_path, stage)
          move_stage_into_output(stage)
        end
      end

      def stream_extracted_to_output(archive_path, format)
        if native_extraction?
          Dir.mktmpdir("omnizip_pipe_out") do |stage|
            call_native_extract(archive_path, stage)
            file = select_extracted_file(regular_files(stage))
            return 0 unless file

            rel, src = file
            stream_file_to_output(src, @entry_name || rel)
          end
          @bytes_written
        else
          fallback_stream_extracted(archive_path, format)
        end
      end

      def extract_ruby_directory(archive_path, format)
        Dir.mktmpdir("omnizip_pipe_out") do |stage|
          ruby_extract_to_stage(archive_path, format, stage)
          move_stage_into_output(stage)
        end
      end

      def fallback_stream_extracted(archive_path, format)
        Dir.mktmpdir("omnizip_pipe_fallback") do |stage|
          ruby_extract_to_stage(archive_path, format, stage)
          file = select_extracted_file(regular_files(stage))
          return 0 unless file

          rel, src = file
          stream_file_to_output(src, @entry_name || rel)
        end
        @bytes_written
      end

      # Move the staged regular files/symlinks into the output directory
      # under the preserve_paths rule and return the filename => bytes map.
      def move_stage_into_output(stage)
        extracted = {}
        each_stage_path(stage) do |rel, path|
          if File.directory?(path) && !File.symlink?(path)
            if @preserve_paths
              dest, = destination_for(rel)
              FileUtils.mkdir_p(dest)
            end
            next
          end

          dest, key = destination_for(rel)
          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.mv(path, dest)
          bytes = File.symlink?(dest) ? 0 : File.size(dest)
          @bytes_written += bytes
          @progress_callback&.call(key, @bytes_written)
          extracted[key] = bytes
        end
        extracted
      end

      def each_stage_path(stage)
        root = File.expand_path(stage)
        Dir.glob(File.join(root, "**", "*"), File::FNM_DOTMATCH).sort.each do |path|
          base = File.basename(path)
          next if DOT_ENTRIES.include?(base)

          rel = path.delete_prefix("#{root}/")
          next if rel.empty?

          yield rel, path
        end
      end

      def regular_files(stage)
        root = File.expand_path(stage)
        Dir.glob(File.join(root, "**", "*"), File::FNM_DOTMATCH).sort.filter_map do |path|
          base = File.basename(path)
          next if DOT_ENTRIES.include?(base)
          next unless File.file?(path) && !File.symlink?(path)

          [path.delete_prefix("#{root}/"), path]
        end
      end

      def select_extracted_file(files)
        if @entry_name
          entry = files.find do |rel, _|
            rel == @entry_name || File.basename(rel) == @entry_name
          end
          raise Errno::ENOENT, "Entry not found: #{@entry_name}" unless entry

          entry
        else
          files.first
        end
      end

      def stream_file_to_output(path, name)
        File.open(path, "rb") do |file|
          while (chunk = file.read(@chunk_size))
            @output.write(chunk)
            @bytes_written += chunk.bytesize
            @progress_callback&.call(name, @bytes_written)
          end
        end
      end

      def write_output_chunks(data, name)
        offset = 0
        while offset < data.bytesize
          chunk = data.byteslice(offset, @chunk_size)
          @output.write(chunk)
          @bytes_written += chunk.bytesize
          @progress_callback&.call(name, @bytes_written)
          offset += chunk.bytesize
        end
      end

      # ---- pure-Ruby format fallbacks ----------------------------------

      def ruby_extract_to_stage(archive_path, format, stage)
        case format
        when :tar
          Omnizip::Formats::Tar.extract(archive_path, stage)
        when :tar_gz, :tar_bz2, :tar_zst, :tar_xz
          Dir.mktmpdir("omnizip_pipe_untar") do |tmp|
            tar_path = File.join(tmp, "payload.tar")
            decompress_single_to_file(archive_path, inner_format(format),
                                      tar_path)
            Omnizip::Formats::Tar.extract(tar_path, stage)
          end
        when :gzip, :bzip2, :zstd, :xz
          out_name = File.basename(archive_path).sub(/\.[^.]+\z/, "")
          out_name = "payload" if out_name.empty?
          decompress_single_to_file(archive_path, format,
                                    File.join(stage, out_name))
        else
          raise Omnizip::UnsupportedFormatError,
                "Unsupported streaming format: #{format}"
        end
      end

      def inner_format(format)
        INNER_FORMATS[format]
      end

      def decompress_single_to_file(input_path, format, out_path)
        FileUtils.mkdir_p(File.dirname(out_path))
        case format
        when :gzip
          Omnizip::Formats::Gzip.decompress(input_path, out_path)
        when :bzip2
          Omnizip::Formats::Bzip2File.decompress(input_path, out_path)
        when :zstd
          File.open(input_path, "rb") do |input|
            File.open(out_path, "wb") do |output|
              Omnizip::Algorithms::Zstandard.new.decompress(input, output)
            end
          end
        when :xz
          File.binwrite(out_path, Omnizip::Formats::Xz.decompress(input_path))
        else
          raise Omnizip::UnsupportedFormatError,
                "Unsupported single-file stream: #{format}"
        end
      end

      # ---- legacy whole-archive fallback -------------------------------

      def stream_buffer_to_output(archive_path)
        archive_data = File.binread(archive_path)
        Omnizip::Buffer.open(archive_data, format: nil) do |archive|
          archive.each_entry do |entry|
            next if entry.directory?

            while (chunk = entry.read(@chunk_size))
              @output.write(chunk)
              @bytes_written += chunk.bytesize
              @progress_callback&.call(entry.name, @bytes_written)
            end
            break
          end
        end
        @bytes_written
      end

      def legacy_buffer_directory(archive_path)
        archive_data = File.binread(archive_path)
        extracted_files = {}
        Omnizip::Buffer.open(archive_data, format: nil) do |archive|
          archive.each_entry do |entry|
            if entry.directory?
              if @preserve_paths
                dest, = destination_for(entry.name)
                FileUtils.mkdir_p(dest)
              end
              next
            end

            dest, key = destination_for(entry.name)
            FileUtils.mkdir_p(File.dirname(dest))
            bytes = 0
            File.open(dest, "wb") do |file|
              while (chunk = entry.read(@chunk_size))
                file.write(chunk)
                bytes += chunk.bytesize
                @bytes_written += chunk.bytesize
                @progress_callback&.call(key, @bytes_written)
              end
            end
            extracted_files[key] = bytes
          end
        end
        extracted_files
      end

      # Resolve an entry name under the output directory, rejecting
      # traversal when preserving paths.
      def destination_for(name)
        clean = name.to_s.tr("\\", "/")
        if @preserve_paths
          root = File.expand_path(@output_dir)
          dest = File.expand_path(clean, root)
          unless dest == root ||
              dest.start_with?("#{root}#{File::SEPARATOR}")
            raise Omnizip::FormatError,
                  "Path traversal detected: #{name}"
          end

          [dest, clean]
        else
          [File.join(@output_dir, File.basename(clean)), clean]
        end
      end
    end
  end
end
