# frozen_string_literal: true

require "fileutils"

module Omnizip
  module Formats
    autoload :FormatSpecLoader, "omnizip/formats/format_spec_loader"

    autoload :SevenZip, "omnizip/formats/seven_zip"
    autoload :Zip, "omnizip/formats/zip"
    autoload :Rar, "omnizip/formats/rar"
    autoload :Rar3, "omnizip/formats/rar3"
    autoload :Rar5, "omnizip/formats/rar5"
    autoload :Tar, "omnizip/formats/tar"
    autoload :Gzip, "omnizip/formats/gzip"
    autoload :Bzip2File, "omnizip/formats/bzip2_file"
    autoload :Xz, "omnizip/formats/xz"

    autoload :Cpio, "omnizip/formats/cpio"
    autoload :Rpm, "omnizip/formats/rpm"
    autoload :Ole, "omnizip/formats/ole"
    autoload :Msi, "omnizip/formats/msi"
    autoload :Xar, "omnizip/formats/xar"
    autoload :Iso, "omnizip/formats/iso"
    autoload :LzmaAlone, "omnizip/formats/lzma_alone"
    autoload :Lzip, "omnizip/formats/lzip"

    autoload :XzConst, "omnizip/formats/xz_const"
    autoload :XzImpl, "omnizip/formats/xz_impl"
    autoload :VERSION, "omnizip/formats/version"
    autoload :Constants, "omnizip/formats/constants"
    autoload :Platform, "omnizip/formats/platform"

    # Error hierarchy — all defined in formats/errors.rb
    autoload :Error, "omnizip/formats/errors"
    autoload :IOError, "omnizip/formats/errors"
    autoload :ParseError, "omnizip/formats/errors"
    autoload :DecompressionError, "omnizip/formats/errors"
    autoload :CompressionError, "omnizip/formats/errors"
    autoload :ChecksumError, "omnizip/formats/errors"
    autoload :UnsupportedFormatError, "omnizip/formats/errors"
    autoload :SignatureError, "omnizip/formats/errors"
    autoload :FormatError, "omnizip/formats/errors"
    autoload :ReadError, "omnizip/formats/errors"
    autoload :SeekError, "omnizip/formats/errors"
    autoload :PluginError, "omnizip/formats/errors"

    # Sub-namespaces — each has its own namespace file with child autoloads
    autoload :System, "omnizip/formats/system"
    autoload :Binary, "omnizip/formats/binary"
    autoload :Huffman, "omnizip/formats/huffman"
    autoload :Models, "omnizip/formats/models"
    autoload :Decompressors, "omnizip/formats/decompressors"
    autoload :Compressors, "omnizip/formats/compressors"
    autoload :Native, "omnizip/formats/native"
    autoload :NativeFormatBridge, "omnizip/formats/native_format_bridge"
    autoload :CAB, "omnizip/formats/cab"
    autoload :CHM, "omnizip/formats/chm"
    autoload :SZDD, "omnizip/formats/szdd"
    autoload :KWAJ, "omnizip/formats/kwaj"
    autoload :HLP, "omnizip/formats/hlp"
    autoload :LIT, "omnizip/formats/lit"
    autoload :OAB, "omnizip/formats/oab"
    autoload :InstallShield, "omnizip/formats/installshield"
    autoload :Extraction, "omnizip/formats/extraction"
    autoload :Collections, "omnizip/formats/collections"
    autoload :Commands, "omnizip/formats/commands"
    autoload :Streaming, "omnizip/formats/streaming"

    # Foundation modules
    autoload :Checksum, "omnizip/formats/checksum"
    autoload :QuantumShared, "omnizip/formats/quantum_shared"

    # Core service classes
    autoload :AlgorithmFactory, "omnizip/formats/algorithm_factory"
    autoload :Plugin, "omnizip/formats/plugin"
    autoload :PluginValidator, "omnizip/formats/plugin_validator"
    autoload :PluginManager, "omnizip/formats/plugin_manager"
    autoload :BaseCompressor, "omnizip/formats/base_compressor"
    autoload :FileEntry, "omnizip/formats/file_entry"
    autoload :FileManager, "omnizip/formats/file_manager"
    autoload :FormatBase, "omnizip/formats/format_base"
    autoload :FormatDetector, "omnizip/formats/format_detector"
    autoload :Validator, "omnizip/formats/validator"
    autoload :ValidationReport, "omnizip/formats/validator"
    autoload :Repairer, "omnizip/formats/repairer"
    autoload :RepairReport, "omnizip/formats/repairer"
    autoload :SalvageReport, "omnizip/formats/repairer"
    autoload :Modifier, "omnizip/formats/modifier"
    autoload :ModificationReport, "omnizip/formats/modifier"
    autoload :OffsetCalculator, "omnizip/formats/offset_calculator"
    autoload :CABOffsetCalculator, "omnizip/formats/offset_calculator"

    # CLI — loading this also registers all format command handlers
    autoload :CLI, "omnizip/formats/cli"

    # Formats whose Decompressor facade has extract_all(archive, output_dir);
    # these are the real extraction paths (the generic Extraction::Extractor
    # expects archive.files[i].data, which the parsers do not populate).
    EXTRACT_ALL_DECOMPRESSORS = {
      cab: "Omnizip::Formats::CAB::Decompressor",
      hlp: "Omnizip::Formats::HLP::Decompressor",
      lit: "Omnizip::Formats::LIT::Decompressor",
      installshield: "Omnizip::Formats::InstallShield::Decompressor",
    }.freeze

    # One-to-one stream formats extracted via Decompressor#decompress.
    STREAM_DECOMPRESSORS = {
      kwaj: "Omnizip::Formats::KWAJ::Decompressor",
      szdd: "Omnizip::Formats::SZDD::Decompressor",
    }.freeze

    # Extraction options understood by CAB::Extractor#extract_all; the
    # documented generic options (parallel:, workers:) have no backend yet.
    CAB_EXTRACT_OPTIONS = %i[salvage preserve_paths set_timestamps progress].freeze

    class << self
      def verbose
        Omnizip.context.memo(self, :verbose) { false }
      end

      def verbose=(value)
        Omnizip.context.write(self, :verbose, value)
      end

      def default_buffer_size
        Omnizip.context.memo(self, :default_buffer_size) { 65_536 }
      end

      def default_buffer_size=(value)
        Omnizip.context.write(self, :default_buffer_size, value)
      end

      def algorithm_factory
        Omnizip.context.memo(self, :algorithm_factory) do
          AlgorithmFactory.new
        end
      end

      def algorithm_factory=(factory)
        Omnizip.context.write(self, :algorithm_factory, factory)
      end

      def plugin_manager
        PluginManager.instance
      end
    end

    self.verbose = false
    self.default_buffer_size = 65_536

    class << self
      # Open and parse an archive with automatic format detection
      #
      # @param path [String] Path to the archive file
      # @param options [Hash] Options to pass to the parser
      # @return [Object] Parsed archive object
      # @raise [UnsupportedFormatError] if format cannot be detected or is unsupported
      #
      # @example
      #   archive = Omnizip::Formats.open('unknown.archive')
      #   archive.files.each { |f| puts f.name }
      def open(path, **options)
        format = detect_format(path)
        parser_class = FormatDetector.parser_for(path)

        unless parser_class
          raise UnsupportedFormatError,
                "Unable to detect format or no parser available for: #{path} (detected: #{format || 'unknown'})"
        end

        case format
        when :chm
          if Native.available? && options.empty?
            begin
              return NativeFormatBridge.chm_header(path)
            rescue RuntimeError
              # Fall back to the pure-Ruby parser on engine error.
            end
          end
          File.open(path, "rb") { |io| parser_class.new(io).parse(**options) }
        when :oab
          raise UnsupportedFormatError,
                "OAB patches have no parsed archive form; " \
                "use Omnizip::Formats::OAB::Decompressor#decompress"
        else
          parser_class.new(System::IOSystem.new).parse(path)
        end
      end

      def detect_format(path)
        FormatDetector.detect(path)
      end

      # Extract files from an archive with automatic format detection
      #
      # @param archive_path [String] Path to the archive
      # @param output_dir [String] Directory to extract to
      # @param options [Hash] Extraction options
      # @option options [Integer] :workers (4) Number of parallel workers (1 = sequential)
      # @option options [Boolean] :preserve_paths (true) Preserve directory structure
      # @option options [Boolean] :overwrite (false) Overwrite existing files
      # @return [Hash] Extraction statistics
      #
      # @example Sequential extraction
      #   Omnizip::Formats.extract('archive.cab', 'output/')
      #
      # @example Parallel extraction with 8 workers
      #   stats = Omnizip::Formats.extract('file.chm', 'docs/', workers: 8)
      #   puts "Extracted #{stats[:extracted]} files"
      def extract(archive_path, output_dir, **)
        format = detect_format(archive_path)
        facade = EXTRACT_ALL_DECOMPRESSORS[format] || STREAM_DECOMPRESSORS[format]

        if facade
          return extract_via_decompressor(Object.const_get(facade).new, format,
                                          archive_path, output_dir, **)
        end

        archive = self.open(archive_path)
        Extraction::Extractor.new(archive, output_dir, **).extract_all
      end

      def info(path)
        archive = self.open(path)
        format = detect_format(path)

        {
          format: format,
          path: path,
          file_count: archive.files.count,
          total_size: archive.files.sum { |f| f.size || 0 },
          compressed_size: File.size(path),
          compression_ratio: calculate_compression_ratio(archive, path),
          files: archive.files.map { |f| file_info(f) },
        }
      end

      private

      def extract_via_decompressor(decompressor, format, path, output_dir, **options)
        extracted =
          case format
          when :cab
            decompressor.salvage = true if options[:salvage]
            cabinet = decompressor.open(path)
            decompressor.extract_all(cabinet, output_dir, **options.slice(*CAB_EXTRACT_OPTIONS))
          when :hlp, :lit, :installshield
            archive = decompressor.open(path)
            decompressor.extract_all(archive, output_dir)
          else
            FileUtils.mkdir_p(output_dir)
            decompressor.decompress(path, File.join(output_dir, File.basename(path, ".*")))
            1
          end

        extracted_files = Dir.glob("#{output_dir}/**/*").select { |f| File.file?(f) }

        {
          extracted: extracted,
          skipped: 0,
          failed: 0,
          bytes: extracted_files.sum { |f| File.size(f) },
        }
      end

      def calculate_compression_ratio(archive, path)
        total_uncompressed = archive.files.sum { |f| f.size || 0 }
        compressed = File.size(path)

        return 0 if total_uncompressed.zero?

        ((compressed.to_f / total_uncompressed) * 100).round(2)
      end

      def file_info(file)
        {
          name: file.name,
          size: file.size,
          compressed_size: file.compressed_size,
          attributes: file.attributes,
          date: file.date,
          time: file.time,
        }
      end
    end
  end
end
