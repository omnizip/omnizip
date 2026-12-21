# frozen_string_literal: true

require "fileutils"

module Omnizip
  module Formats
    module LIT
      # Decompressor for Microsoft Reader LIT files
      #
      # Handles complete LIT file extraction including:
      # - Parsing complex LIT structure with Parser
      # - DataSpace/Storage sections with transform layers
      # - LZX decompression with ResetTable
      # - Manifest-based filename restoration
      # - Section caching for efficiency
      #
      # Based on the openclit/SharpLit reference implementation.
      #
      # NOTE: DES encryption (DRM) is not supported.
      class Decompressor
        attr_reader :io_system, :parser
        attr_accessor :buffer_size

        # Default buffer size for decompression
        DEFAULT_BUFFER_SIZE = 8192

        def initialize(io_system = nil, algorithm_factory = nil)
          @io_system = io_system || System::IOSystem.new
          @algorithm_factory = algorithm_factory || Omnizip::Formats.algorithm_factory
          @parser = Parser.new(@io_system)
          @section_cache = {}
          @buffer_size = DEFAULT_BUFFER_SIZE
        end

        # Open and parse a LIT file
        #
        # @param filename [String] Path to LIT file
        # @return [Models::LITFile] Parsed LIT file structure
        # @raise [Omnizip::Formats::ParseError] if file is invalid
        # @raise [NotImplementedError] if file is DRM-encrypted
        def open(filename)
          lit_file = @parser.parse(filename)

          # Store filename for later extraction
          lit_file.filename = filename

          # The engine reports DRM accurately (the pure-Ruby heuristic did
          # not); keep DRM files openable for metadata listing and raise on
          # extraction instead.
          lit_file
        end

        # Close a LIT file (no-op for compatibility)
        #
        # @param _lit_file [Models::LITFile] LIT file to close
        # @return [void]
        def close(_lit_file)
          # No resources to free in the file object itself
          # File handles are managed separately during extraction
          @section_cache.clear
          nil
        end

        # Extract a file from LIT archive (wrapper for extract_file)
        #
        # @param lit_file [Models::LITFile] Parsed LIT file
        # @param file [Models::LITDirectoryEntry] File entry to extract
        # @param output_path [String] Where to write extracted file
        # @return [Integer] Bytes written
        # @raise [ArgumentError] if parameters are invalid
        # @raise [NotImplementedError] if file is encrypted
        # @raise [Omnizip::Formats::DecompressionError] if extraction fails
        def extract(lit_file, file, output_path)
          raise ArgumentError, "Header must not be nil" unless lit_file
          raise ArgumentError, "File must not be nil" unless file
          raise ArgumentError, "Output path must not be nil" unless output_path

          # Check for encryption
          if lit_file.encrypted?
            raise NotImplementedError,
                  "Encrypted sections not yet supported. " \
                  "DRM level: #{lit_file.drm_level}"
          end

          # Use extract_file with file name
          internal_name = file.is_a?(String) ? file : file.name
          extract_file(lit_file, internal_name, output_path)
        end

        # Extract a file by name from LIT archive
        #
        # @param lit_file [Models::LITFile] Parsed LIT file
        # @param internal_name [String] Internal filename
        # @param output_path [String] Where to write extracted file
        # @return [Integer] Bytes written
        # @raise [Omnizip::Formats::DecompressionError] if extraction fails
        def extract_file(lit_file, internal_name, output_path)
          raise ArgumentError, "LIT file required" unless lit_file
          raise ArgumentError, "Internal name required" unless internal_name
          raise ArgumentError, "Output path required" unless output_path

          # allowed: native-tier attribute exposed by the Rust-backed parser model
          native = lit_file.respond_to?(:native_lit) ? lit_file.native_lit : nil
          if native
            begin
              data = native.extract(internal_name)
              handle = @io_system.open(output_path, Constants::MODE_WRITE)
              begin
                handle.write(data)
              ensure
                handle.close
              end
              return data.bytesize
            rescue RuntimeError
              # Fall through to the pure-Ruby path to reproduce its error
              # classes/messages on engine rejection.
            end
          end

          # Find directory entry
          entry = lit_file.directory.find(internal_name)
          unless entry
            raise Omnizip::Formats::DecompressionError,
                  "File not found: #{internal_name}"
          end

          # Get section data (cached or decompressed)
          section_data = get_section_data(lit_file, entry.section)

          # Extract file from section
          file_data = section_data[entry.offset, entry.size]

          # Check if extraction was successful
          unless file_data
            raise Omnizip::Formats::DecompressionError,
                  "Failed to extract file #{entry.name}: " \
                  "offset=#{entry.offset}, size=#{entry.size}, section_data_size=#{section_data&.bytesize || 0}"
          end

          # Write to output
          output_handle = @io_system.open(output_path, Constants::MODE_WRITE)
          begin
            @io_system.write(output_handle, file_data)
          ensure
            @io_system.close(output_handle)
          end

          file_data.bytesize
        end

        # Extract all files from LIT archive
        #
        # @param lit_file [Models::LITFile] Parsed LIT file
        # @param output_dir [String] Directory to extract to
        # @param use_manifest [Boolean] Use manifest for filenames
        # @return [Integer] Number of files extracted
        def extract_all(lit_file, output_dir, use_manifest: true)
          raise ArgumentError, "Header must not be nil" unless lit_file

          unless output_dir
            raise ArgumentError,
                  "Output directory must not be nil"
          end

          ::FileUtils.mkdir_p(output_dir)

          extracted = 0

          # Extract each directory entry
          lit_file.directory.entries.each do |entry|
            # Skip root entry and directories (ending with /)
            next if entry.root? || entry.name.end_with?("/")

            # Determine output filename
            if use_manifest && lit_file.manifest
              mapping = lit_file.manifest.find_by_internal(entry.name)
              filename = mapping ? mapping.original_name : entry.name
            else
              filename = entry.name
            end

            # Sanitize filename and convert path separators
            # Replace :: prefix and convert / to proper path separator
            filename = sanitize_path(filename)

            # Create output path (join with output_dir)
            output_path = ::File.join(output_dir, filename)

            # Create subdirectories if needed
            file_dir = ::File.dirname(output_path)
            ::FileUtils.mkdir_p(file_dir) unless ::File.directory?(file_dir)

            # Extract file
            extract_file(lit_file, entry.name, output_path)
            extracted += 1
          end

          extracted
        end

        # List all files in LIT archive
        #
        # @param lit_file [Models::LITFile] Parsed LIT file
        # @param use_manifest [Boolean] Show original filenames
        # @return [Array<Hash>] File information
        def list_files(lit_file, use_manifest: true)
          raise ArgumentError, "LIT file required" unless lit_file

          lit_file.directory.entries.reject(&:root?).map do |entry|
            info = {
              internal_name: entry.name,
              section: entry.section,
              offset: entry.offset,
              size: entry.size,
            }

            if use_manifest && lit_file.manifest
              mapping = lit_file.manifest.find_by_internal(entry.name)
              if mapping
                info[:original_name] = mapping.original_name
                info[:content_type] = mapping.content_type
              end
            end

            info
          end
        end

        private

        # Sanitize filename for cross-platform compatibility
        #
        # Windows does not allow: \ / : * ? " < > |
        # LIT internal files often use :: prefix (e.g., ::DataSpace)
        #
        # @param filename [String] Original filename
        # @return [String] Sanitized filename safe for all platforms
        def sanitize_filename(filename)
          # Replace colons with underscores (except drive letter on Windows)
          # Also handle other Windows-invalid characters
          sanitized = filename.gsub(/[:<>"|?*]/, "_")

          # Remove leading underscores that resulted from :: prefix
          sanitized = sanitized.sub(/^_+/, "") if sanitized.start_with?("_")

          # Ensure we don't return empty string
          sanitized = "_unnamed_" if sanitized.empty?

          sanitized
        end

        # Sanitize path for cross-platform compatibility
        #
        # Handles LIT paths like:
        # - /data/bill2/content -> data/bill2/content
        # - ::DataSpace/NameList -> DataSpace/NameList
        # - ::DataSpace/Storage/EbEncryptDS/Content -> DataSpace/Storage/EbEncryptDS/Content
        #
        # @param path [String] Original path
        # @return [String] Sanitized path safe for all platforms
        def sanitize_path(path)
          # Remove leading slash
          sanitized = path.sub(/^\/+/, "")

          # Handle :: prefix (common in LIT files)
          if sanitized.start_with?("::")
            sanitized = sanitized[2..]
          end

          # Remove null bytes and other non-printable characters
          sanitized = sanitized.gsub(/[\x00-\x1F\x7F]/, "_")

          # Replace colons and other Windows-invalid characters with underscores
          sanitized = sanitized.gsub(/[:<>"|?*]/, "_")

          # Ensure we don't return empty string
          if sanitized.empty?
            sanitized = "_unnamed_"
          end

          sanitized
        end

        # Get section data (cached or freshly decompressed)
        #
        # @param lit_file [Models::LITFile] Parsed LIT file
        # @param section_id [Integer] Section ID
        # @return [String] Decompressed section data
        def get_section_data(lit_file, section_id)
          # Check cache first
          return @section_cache[section_id] if @section_cache[section_id]

          # Section 0 is uncompressed content
          if section_id.zero?
            data = read_uncompressed_content(lit_file)
          else
            # Get section info (sections array is indexed by section_id)
            section = lit_file.sections[section_id]
            unless section
              raise Omnizip::Formats::DecompressionError,
                    "Section #{section_id} not found"
            end

            # Decompress section
            data = decompress_section(lit_file, section)
          end

          # Cache for future use
          @section_cache[section_id] = data

          data
        end

        # Read uncompressed content from section 0
        def read_uncompressed_content(lit_file)
          filename = lit_file.filename
          handle = @io_system.open(filename, Constants::MODE_READ)

          begin
            # Section 0 starts at content_offset
            @io_system.seek(handle, lit_file.content_offset, Constants::SEEK_START)

            # Read all remaining data from content_offset to EOF
            file_size = ::File.size(filename)
            @io_system.read(handle, file_size - lit_file.content_offset)
          ensure
            @io_system.close(handle)
          end
        end

        # Decompress a section with transforms
        def decompress_section(lit_file, section)
          lit_file.filename

          # Read transform list
          transform_path = Binary::LITStructures::Paths::STORAGE +
            section.name +
            Binary::LITStructures::Paths::TRANSFORM_LIST

          transform_entry = lit_file.directory.find(transform_path)
          unless transform_entry
            raise Omnizip::Formats::DecompressionError,
                  "Transform list not found for section: #{section.name}"
          end

          transforms = read_transforms(lit_file, transform_entry)

          # Read content
          content_path = Binary::LITStructures::Paths::STORAGE +
            section.name +
            Binary::LITStructures::Paths::CONTENT

          content_entry = lit_file.directory.find(content_path)
          unless content_entry
            raise Omnizip::Formats::DecompressionError,
                  "Content not found for section: #{section.name}"
          end

          data = read_entry_data(lit_file, content_entry)

          # If content entry is empty, try reading section data directly from file
          # This handles LIT files where MSCompressed metadata is invalid/empty
          if data.empty? && section.name == "MSCompressed"
            data = read_section_data_from_file(lit_file, section)
          end

          # Read control data
          control_path = Binary::LITStructures::Paths::STORAGE +
            section.name +
            Binary::LITStructures::Paths::CONTROL_DATA

          control_entry = lit_file.directory.find(control_path)
          control_data = if control_entry
                           read_entry_data(lit_file,
                                           control_entry)
                         end

          # Apply transforms in order
          transforms.each do |transform_guid|
            case transform_guid
            when Binary::LITStructures::GUIDs::DESENCRYPT
              raise NotImplementedError,
                    "DES encryption not supported"
            when Binary::LITStructures::GUIDs::LZXCOMPRESS
              data = decompress_lzx_section(lit_file, section, data, control_data)
            when Binary::LITStructures::GUIDs::IDENTITY
              # No-op/identity transform - pass data through unchanged
              next
            else
              # Unknown transform - check if it's the AOLL tag (invalid metadata)
              # If data was read directly, return it as-is
              if transform_guid.include?("4F4C") || transform_guid.include?("AOLL")
                # This is the AOLL directory chunk, indicating invalid transform metadata
                # Return the data as-is (may be uncompressed or custom format)
                next
              end

              raise Omnizip::Formats::DecompressionError,
                    "Unknown transform GUID: #{transform_guid}"
            end
          end

          data
        end

        # Read transforms from transform list
        def read_transforms(lit_file, entry)
          data = read_entry_data(lit_file, entry)

          transforms = []
          pos = 0

          while pos + 16 <= data.bytesize
            guid_bytes = data[pos, 16]
            guid = format_guid(guid_bytes)
            transforms << guid
            pos += 16
          end

          transforms
        end

        # Format GUID bytes as string
        def format_guid(bytes)
          parts = bytes.unpack("VvvnH12")
          format(
            "{%08X-%04X-%04X-%04X-%s}",
            parts[0], parts[1], parts[2], parts[3], parts[4].upcase
          )
        end

        # Read entry data from file
        def read_entry_data(lit_file, entry)
          filename = lit_file.filename
          handle = @io_system.open(filename, Constants::MODE_READ)

          begin
            @io_system.seek(
              handle,
              lit_file.content_offset + entry.offset,
              Constants::SEEK_START,
            )
            @io_system.read(handle, entry.size)
          ensure
            @io_system.close(handle)
          end
        end

        # Read section data directly from file (for when Content entry is empty)
        # This calculates where the section data actually starts and reads it
        def read_section_data_from_file(lit_file, section)
          filename = lit_file.filename

          # Find the section ID for this section
          section_id = lit_file.sections.index(section)
          return "" unless section_id

          # Calculate where section 0 data ends
          section_0_entries = lit_file.directory.entries.select do |e|
            e.section.zero?
          end
          section_0_data = section_0_entries.reject do |e|
            e.name.start_with?("::DataSpace") ||
              e.name.end_with?("/") ||
              e.name.start_with?("/DRM")
          end
          max_end = section_0_data.map { |e| e.offset + e.size }.max

          # Section data starts after section 0 data
          section_start = lit_file.content_offset + max_end

          # Calculate section end by finding files in this section
          section_entries = lit_file.directory.entries.select do |e|
            e.section == section_id
          end
          max_section_end = section_entries.map { |e| e.offset + e.size }.max

          # Read the section data
          handle = @io_system.open(filename, Constants::MODE_READ)
          begin
            @io_system.seek(handle, section_start, Constants::SEEK_START)
            @io_system.read(handle, max_section_end)
          ensure
            @io_system.close(handle)
          end
        end

        # Decompress LZX section with ResetTable
        def decompress_lzx_section(lit_file, section, compressed_data,
  control_data)
          # Parse control data
          unless control_data && control_data.bytesize >= 32
            raise Omnizip::Formats::DecompressionError,
                  "Invalid LZX control data"
          end

          control = Binary::LITStructures::LZXControlData.read(control_data)

          unless control.tag == Binary::LITStructures::Tags::LZXC
            raise Omnizip::Formats::DecompressionError,
                  "Invalid LZXC tag: #{format('0x%08X', control.tag)}"
          end

          # Calculate window size
          window_size = 15
          size_code = control.window_size_code
          while size_code.positive?
            size_code >>= 1
            window_size += 1
          end

          if window_size < 15 || window_size > 21
            raise Omnizip::Formats::DecompressionError,
                  "Invalid LZX window size: #{window_size}"
          end

          # Read reset table
          reset_table_path = Binary::LITStructures::Paths::STORAGE +
            section.name +
            "/Transform/#{Binary::LITStructures::GUIDs::LZXCOMPRESS}/InstanceData/ResetTable"

          reset_entry = lit_file.directory.find(reset_table_path)
          unless reset_entry
            raise Omnizip::Formats::DecompressionError,
                  "ResetTable not found for section: #{section.name}"
          end

          reset_data = read_entry_data(lit_file, reset_entry)
          reset_table = parse_reset_table(reset_data)

          # Decompress with reset points
          decompress_with_reset_table(
            compressed_data,
            reset_table,
            window_size,
          )
        end

        # Parse reset table
        def parse_reset_table(data)
          header = Binary::LITStructures::ResetTableHeader.read(data[0, 40])

          unless header.version == 3
            raise Omnizip::Formats::DecompressionError,
                  "Unsupported ResetTable version: #{header.version}"
          end

          # Read reset entries (skip first which is always 0)
          entry_offset = header.header_length + 8
          num_entries = header.num_entries

          reset_points = []
          (num_entries - 1).times do |_i|
            break if entry_offset + 8 > data.bytesize

            offset_low = data[entry_offset, 4].unpack1("V")
            offset_high = data[entry_offset + 4, 4].unpack1("V")

            if offset_high != 0
              raise Omnizip::Formats::DecompressionError,
                    "64-bit reset point not supported"
            end

            reset_points << offset_low
            entry_offset += 8
          end

          {
            uncompressed_length: header.uncompressed_length,
            compressed_length: header.compressed_length,
            reset_interval: header.reset_interval,
            reset_points: reset_points,
          }
        end

        # Decompress with reset table
        def decompress_with_reset_table(compressed_data, reset_table, window_size)
          uncompressed = String.new(capacity: reset_table[:uncompressed_length])

          # Create LZX decompressor
          input_handle = System::MemoryHandle.new(compressed_data)
          output_handle = System::MemoryHandle.new("", Constants::MODE_WRITE)

          decompressor = Decompressors::LZX.new(window_size)

          window_bytes = 1 << window_size
          reset_table[:reset_interval]
          reset_points = [0] + reset_table[:reset_points]

          bytes_remaining = reset_table[:uncompressed_length]
          compressed_pos = 0
          0

          # Process each reset block
          reset_points.each_with_index do |reset_point, idx|
            next_reset = reset_points[idx + 1] || compressed_data.bytesize

            compressed_size = next_reset - reset_point
            output_size = [bytes_remaining, window_bytes].min

            if output_size.positive?
              # Decompress this block
              input_chunk = compressed_data[compressed_pos, compressed_size]
              input_handle = System::MemoryHandle.new(input_chunk)
              output_handle = System::MemoryHandle.new("", Constants::MODE_WRITE)

              decompressor.reset if idx.positive?
              decompressor.decompress_chunk(
                input_handle,
                output_handle,
                compressed_size,
                output_size,
              )

              uncompressed << output_handle.data
              compressed_pos += compressed_size
              bytes_remaining -= output_size
            end

            break if bytes_remaining <= 0
          end

          uncompressed
        end
      end
    end
  end
end
