# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Omnizip
  # Bounded-memory file-to-file and directory streaming APIs.
  #
  # ZIP and TAR archive creation rides the engine's native
  # `ZipStreamWriter` / `TarStreamWriter` (0.21.169): entry bodies are
  # copied in fixed chunks and never buffered, so memory is O(entries)
  # metadata plus the copy buffer. Directory extraction rides the
  # engine's `extract_to_dir_with_options` streaming extraction for TAR,
  # compressed TAR wrappers, single-file gzip/bzip2/zstd/xz and ZIP.
  #
  # Without the native extension the same calls fall back to the
  # pure-Ruby writers/readers (ZIP extraction still streams STORE and
  # DEFLATE entries through `Formats::Zip::Reader#read_entry_stream`).
  #
  # 7z has no incremental engine writer/reader path in 0.21.169: input
  # streams are spilled to disk in fixed chunks, then handed to the
  # engine's deterministic writer or the Ruby reader. Those paths are
  # the documented one-shot fallbacks: the writer materializes the
  # archive, and a 7z solid folder is decoded as a unit.
  module Streaming
    # Default read/write chunk size for streaming spills and copies.
    DEFAULT_CHUNK_SIZE = 64 * 1024

    # Output extension -> archive format handled by the streaming API.
    WRITE_FORMAT_EXTENSIONS = {
      ".zip" => :zip,
      ".tar" => :tar,
      ".7z" => :seven_zip,
      ".gz" => :gzip,
      ".bz2" => :bzip2,
      ".xz" => :xz,
      ".zst" => :zstd,
    }.freeze

    # Format aliases accepted by the +format:+ keyword.
    READ_FORMAT_ALIASES = {
      zip: :zip,
      tar: :tar,
      seven_zip: :seven_zip,
      "7z": :seven_zip,
      tar_gz: :tar_gz,
      tgz: :tar_gz,
      "tar.gz": :tar_gz,
      tar_bz2: :tar_bz2,
      tbz2: :tar_bz2,
      tbz: :tar_bz2,
      "tar.bz2": :tar_bz2,
      tar_zst: :tar_zst,
      tzst: :tar_zst,
      "tar.zst": :tar_zst,
      tar_xz: :tar_xz,
      txz: :tar_xz,
      "tar.xz": :tar_xz,
      gzip: :gzip,
      gz: :gzip,
      bzip2: :bzip2,
      bz2: :bzip2,
      zstd: :zstd,
      zst: :zstd,
      xz: :xz,
    }.freeze

    # Formats whose single-file compressed stream the extraction engine
    # streams (TAR.XZ is a bounded buffered fallback in the engine).
    STREAMING_EXTRACTION_FORMATS = %i[
      zip tar tar_gz tar_bz2 tar_zst tar_xz gzip bzip2 zstd xz
    ].freeze

    class << self
      # Whether the loaded native extension exposes the bounded-memory
      # TAR/ZIP stream writers.
      def native_writers?
        Omnizip::Formats::Native.stream_writers_available?
      end

      # Whether the loaded native extension exposes the deterministic 7z
      # writer binding.
      def native_7z_writer?
        Omnizip::Formats::Native.seven_zip_writer_available?
      end

      # Whether the loaded native extension exposes the streaming
      # extraction API (`extract_to_dir_with_options`).
      def native_extraction?
        Omnizip::Extraction::Native.stream_extract_available?
      end

      # Normalize a format symbol or string to the canonical symbol.
      #
      # @param format [Symbol, String, nil]
      # @return [Symbol, nil]
      def normalize_format(format)
        return nil if format.nil?

        key = format.to_sym
        READ_FORMAT_ALIASES.fetch(key, key)
      end

      # Resolve the output format for +compress_file+: an explicit format
      # wins, otherwise the output extension routes (ZIP when unknown).
      #
      # @param output_path [String]
      # @param format [Symbol, String, nil]
      # @return [Symbol]
      def resolve_write_format(output_path, format = nil)
        fmt = normalize_format(format) || :zip
        return fmt unless fmt == :zip

        WRITE_FORMAT_EXTENSIONS[::File.extname(output_path.to_s).downcase] || :zip
      end

      # Resolve the input format for +decompress_file+ / +extract_archive+:
      # explicit format, then filename, then magic bytes.
      #
      # @param path [String]
      # @param format [Symbol, String, nil]
      # @return [Symbol]
      def resolve_read_format(path, format = nil)
        return normalize_format(format) if format

        lower = path.to_s.downcase
        return :tar_gz if lower.end_with?(".tar.gz", ".tgz")
        return :tar_bz2 if lower.end_with?(".tar.bz2", ".tbz2", ".tbz")
        return :tar_zst if lower.end_with?(".tar.zst", ".tar.zstd", ".tzst")
        return :tar_xz if lower.end_with?(".tar.xz", ".txz")

        case ::File.extname(path.to_s).downcase
        when ".zip" then :zip
        when ".tar" then :tar
        when ".7z" then :seven_zip
        when ".gz" then :gzip
        when ".bz2" then :bzip2
        when ".zst" then :zstd
        when ".xz" then :xz
        else detect_path_format(path)
        end
      end

      # Sniff an archive/compressed-stream format from a file's magic
      # bytes (first 512 bytes).
      #
      # @param path [String]
      # @return [Symbol] canonical format symbol or :unknown
      def detect_path_format(path)
        head = ::File.open(path.to_s, "rb") { |f| f.read(512) }.to_s.b
        return :zip if head.start_with?("PK\x03\x04".b, "PK\x05\x06".b,
                                        "PK\x07\x08".b)
        return :seven_zip if head.start_with?("7z\xBC\xAF\x27\x1C".b)
        return :gzip if head.byteslice(0, 2) == "\x1F\x8B".b
        if head.byteslice(0, 3) == "BZh".b &&
            head.byteslice(3, 1)&.match?(/[1-9]/)
          return :bzip2
        end
        return :zstd if head.byteslice(0, 4) == "\x28\xB5\x2F\xFD".b
        return :xz if head.byteslice(0, 6) == "\xFD7zXZ\x00".b
        return :tar if head.byteslice(257, 5) == "ustar"

        :unknown
      rescue SystemCallError
        :unknown
      end

      # Compress one file into an archive, file to file, with bounded
      # memory.
      #
      # ZIP and TAR use the engine's streaming writers: entry bodies are
      # copied in fixed chunks and never loaded whole. 7z spills the input
      # to disk and then uses the deterministic 7z writer (one-shot: the
      # archive is materialized in memory by the engine/Ruby writer).
      # Single-file stream formats (.gz/.bz2/.xz/.zst) delegate to the
      # existing one-shot convenience path.
      #
      # @param input_path [String] Source file
      # @param output_path [String] Destination archive
      # @param format [Symbol, String, nil] Output format (default: from
      #   the output extension, then :zip)
      # @param options [Hash] :entry_name, :mtime, :mode, :compression
      #   (:store/:deflate for ZIP), :level (delegated formats)
      # @return [String] +output_path+
      def compress_file(input_path, output_path, format: nil, **options)
        unless ::File.exist?(input_path)
          raise Errno::ENOENT, "Input file not found: #{input_path}"
        end
        if ::File.directory?(input_path)
          raise ArgumentError, "Input is a directory: #{input_path}"
        end

        fmt = resolve_write_format(output_path, format)
        case fmt
        when :zip, :tar
          if native_writers?
            native_compress_file(fmt, input_path, output_path, **options)
          else
            legacy_compress_archive(fmt, input_path, output_path, **options)
          end
        when :seven_zip
          compress_7z_file(input_path, output_path, **options)
        when :gzip, :bzip2, :xz, :zstd
          legacy_compress_single_or_tar(input_path, output_path, options)
        else
          legacy_compress_archive(fmt, input_path, output_path, **options)
        end
        output_path
      end

      # Compress a directory into a ZIP or TAR archive with bounded
      # memory: each entry body is streamed straight from disk through
      # the engine's stream writer. 7z delegates to the existing writer
      # (one-shot fallback: the archive is materialized in memory).
      #
      # @param input_dir [String] Source directory
      # @param output_path [String] Destination archive
      # @param format [Symbol, String, nil] Output format (default: from
      #   the output extension, then :zip)
      # @param recursive [Boolean] Include subdirectories (default true)
      # @param options [Hash] :compression (:store/:deflate for ZIP),
      #   :mtime, :mode, :level (delegated formats)
      # @return [String] +output_path+
      def compress_directory(input_dir, output_path, format: nil,
                             recursive: true, **options)
        unless ::File.exist?(input_dir)
          raise Errno::ENOENT, "Input directory not found: #{input_dir}"
        end
        unless ::File.directory?(input_dir)
          raise ArgumentError, "Input is not a directory: #{input_dir}"
        end

        fmt = resolve_write_format(output_path, format)
        if %i[zip tar].include?(fmt)
          if native_writers?
            native_compress_directory(fmt, input_dir, output_path, recursive,
                                      **options)
          else
            legacy_compress_directory(fmt, input_dir, output_path, recursive,
                                      **options)
          end
        else
          Omnizip.compress_directory(input_dir, output_path, format: fmt,
                                     recursive: recursive, **options)
        end
        output_path
      end

      # Decompress a single-file compressed stream or extract the first
      # (or named) entry of an archive to +output_path+, file to file.
      #
      # ZIP/TAR/TAR.GZ/TAR.BZ2/TAR.ZST/GZIP/BZIP2/ZSTD use the streaming
      # extraction engine; 7z uses the disk-spilled Ruby reader (solid
      # folders decode as a unit). ZIP streaming uses the incremental
      # reader directly so STORE/DEFLATE entries stay bounded.
      #
      # @param input_path [String] Archive or compressed file
      # @param output_path [String] Destination file
      # @param format [Symbol, String, nil] Input format (detected)
      # @param entry_name [String, nil] Entry to extract (default: first
      #   non-directory entry)
      # @param options [Hash] :chunk_size, :buffer_size, :password,
      #   :max_total_size, :max_entry_size, :max_entry_count, :max_ratio
      # @return [String] +output_path+
      def decompress_file(input_path, output_path, format: nil,
                          entry_name: nil, **options)
        unless ::File.exist?(input_path)
          raise Errno::ENOENT, "Input file not found: #{input_path}"
        end

        fmt = resolve_read_format(input_path, format)
        if fmt == :unknown &&
            Omnizip::Convenience::SINGLE_FILE_DECOMPRESSORS.key?(
              ::File.extname(input_path).downcase,
            )
          return Omnizip.decompress_file(input_path, output_path)
        end

        opts = options.merge(
          format: fmt,
          entry_name: entry_name,
          source_name: ::File.basename(input_path.to_s),
        )
        ::File.open(input_path, "rb") do |input|
          ::File.open(output_path, "wb") do |output|
            Omnizip::Pipe.decompress(input, output: output, **opts)
          end
        end
        output_path
      end

      # Extract an archive to a directory with bounded memory.
      #
      # Uses the engine's streaming extraction (`extract_to_dir_with_options`)
      # for TAR, compressed TAR wrappers, single-file compressed streams
      # and ZIP; 7z uses the disk-spilled Ruby reader path. Returns the
      # extracted file paths (matching +Omnizip.extract_archive+).
      #
      # @param archive_path [String] Archive file
      # @param output_dir [String] Destination directory
      # @param format [Symbol, String, nil] Input format (detected)
      # @param options [Hash] :preserve_paths, :buffer_size, :password,
      #   :max_total_size, :max_entry_size, :max_entry_count, :max_ratio
      # @return [Array<String>] Extracted file paths
      def extract_archive(archive_path, output_dir, format: nil, **options)
        unless ::File.exist?(archive_path)
          raise Errno::ENOENT, "Archive not found: #{archive_path}"
        end

        fmt = resolve_read_format(archive_path, format)
        preserve = options.fetch(:preserve_paths, true)
        opts = options.merge(
          format: fmt,
          source_name: ::File.basename(archive_path.to_s),
        )
        result = ::File.open(archive_path, "rb") do |input|
          Omnizip::Pipe.decompress(input, output_dir: output_dir, **opts)
        end
        result.keys.map do |name|
          if preserve
            ::File.join(output_dir, name)
          else
            ::File.join(output_dir, ::File.basename(name))
          end
        end
      end

      private

      def native_compress_file(fmt, input_path, output_path, **options)
        entry_name = options[:entry_name] || ::File.basename(input_path)
        stat = ::File.stat(input_path)
        mtime = options[:mtime] ? options[:mtime].to_i : stat.mtime.to_i
        mode = options[:mode] ? options[:mode].to_i : (stat.mode & 0o7777)
        writer = if fmt == :zip
                   compression =
                     (options[:compression] || :deflate).to_s
                   Omnizip::Formats::Native::ZipStreamWriter.create(
                     output_path.to_s, compression
                   )
                 else
                   Omnizip::Formats::Native::TarStreamWriter.create(
                     output_path.to_s
                   )
                 end
        writer.add_file(entry_name, input_path.to_s, mtime, mode)
        writer.finish
      end

      # Pure-Ruby fallback for TAR/ZIP creation: the format writer holds
      # the entry body in memory (one-shot fallback, documented).
      def legacy_compress_archive(fmt, input_path, output_path, **options)
        entry_name = options[:entry_name] || ::File.basename(input_path)
        handler_options = options.reject do |key, _|
          %i[entry_name chunk_size buffer_size compression level mtime mode
             algorithm].include?(key)
        end
        Omnizip::ArchiveHandler.for(fmt).create(output_path, **handler_options) do |archive|
          archive.add(entry_name, input_path)
        end
      end

      # Single-file stream formats keep the existing convenience path
      # (one-shot in the Ruby codec wrappers).
      def legacy_compress_single_or_tar(input_path, output_path, options)
        Omnizip.compress_file(input_path, output_path, **options)
      end

      def native_compress_directory(fmt, input_dir, output_path, recursive,
                                    **options)
        writer = if fmt == :zip
                   compression =
                     (options[:compression] || :deflate).to_s
                   Omnizip::Formats::Native::ZipStreamWriter.create(
                     output_path.to_s, compression
                   )
                 else
                   Omnizip::Formats::Native::TarStreamWriter.create(
                     output_path.to_s
                   )
                 end
        root = ::File.expand_path(input_dir)
        walk_directory(root, recursive) do |full, rel, dir|
          stat = ::File.stat(full)
          mtime = options[:mtime] ? options[:mtime].to_i : stat.mtime.to_i
          mode = options[:mode] ? options[:mode].to_i : (stat.mode & 0o7777)
          if dir
            writer.add_directory("#{rel}/", mtime, mode)
          else
            writer.add_file(rel, full, mtime, mode)
          end
        end
        writer.finish
      end

      def legacy_compress_directory(fmt, input_dir, output_path, recursive,
                                    **options)
        handler_options = options.reject do |key, _|
          %i[entry_name chunk_size buffer_size compression level mtime mode
             algorithm].include?(key)
        end
        root = ::File.expand_path(input_dir)
        Omnizip::ArchiveHandler.for(fmt).create(output_path, **handler_options) do |archive|
          walk_directory(root, recursive) do |full, rel, dir|
            if dir
              archive.add("#{rel}/")
            else
              archive.add(rel, full)
            end
          end
        end
      end

      # Yield [full_path, relative_archive_name, directory?] for the
      # directory contents in sorted order. Directory entries are yielded
      # even when +recursive+ is false, matching compress_directory.
      def walk_directory(root, recursive, &block)
        full_root = ::File.expand_path(root)
        walk_directory_entries(full_root, full_root, recursive, &block)
      end

      def walk_directory_entries(full_root, dir, recursive, &block)
        ::Dir.children(dir).sort.each do |entry|
          full = ::File.join(dir, entry)
          rel = full.delete_prefix("#{full_root}#{::File::SEPARATOR}")
                   .tr("\\", "/")
          if ::File.directory?(full) && !::File.symlink?(full)
            block.call(full, rel, true)
            walk_directory_entries(full_root, full, true, &block) if recursive
          elsif ::File.file?(full) ||
              (::File.symlink?(full) && !::File.directory?(full))
            block.call(full, rel, false)
          end
        end
      end

      # 7z file-to-file: native deterministic writer when available,
      # otherwise the Ruby 7z writer. Both materialize the archive.
      def compress_7z_file(input_path, output_path, **options)
        entry_name = options[:entry_name] || ::File.basename(input_path)
        if native_7z_writer?
          method = (options[:compression] || options[:algorithm] || :lzma2).to_s
          stat = ::File.stat(input_path)
          mtime = options[:mtime] ? options[:mtime].to_i : stat.mtime.to_i
          mode = options[:mode] ? options[:mode].to_i : (stat.mode & 0o7777)
          writer = Omnizip::Formats::Native::SevenZipWriter.create(
            output_path.to_s, method
          )
          writer.add_file(entry_name, input_path.to_s, mtime, mode)
          writer.finish
        else
          legacy_compress_archive(:seven_zip, input_path, output_path,
                                  entry_name: entry_name)
        end
      end
    end
  end
end
