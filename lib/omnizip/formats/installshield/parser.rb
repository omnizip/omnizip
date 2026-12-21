# frozen_string_literal: true

module Omnizip
  module Formats
    module InstallShield
      # Parser reads InstallShield 5+ header files (data1.hdr)
      #
      # The header file contains a common header, a cab descriptor, a file
      # table with directory/file offsets, component and file group linked
      # lists, file descriptors, and the name strings. Volume files are opened
      # later, during extraction, so parsing never touches the data volumes.
      class Parser
        # Refuse absurd header files before allocating anything
        MAX_HEADER_SIZE = 64 * 1024 * 1024

        # Refuse absurd table sizes even when they would fit in the header
        MAX_FILE_COUNT = 1_000_000
        MAX_DIRECTORY_COUNT = 100_000

        # Refuse pathologically long name strings
        MAX_STRING_LENGTH = 4096

        # Maximum number of linked-list nodes per chain
        MAX_LIST_NODES = 10_000

        attr_reader :io_system

        # Initialize a parser
        #
        # @param io_system [System::IOSystem, nil] I/O system for reading
        def initialize(io_system = nil)
          @io_system = io_system || System::IOSystem.new
          @data = nil
          @cabinet = nil
          @desc_base = 0
          @table_base = 0
          @table = []
          @major_version = 5
        end

        # Parse an InstallShield header file
        #
        # @param filename [String] Path to data1.hdr (or an equivalent header)
        # @return [Models::InstallShieldCabinet] Parsed cabinet
        # @raise [Omnizip::Formats::ParseError] if the header is malformed
        # @raise [Omnizip::Formats::UnsupportedFormatError] if the version is unsupported
        def parse(filename)
          if Native.available?
            begin
              return NativeFormatBridge.installshield_cabinet_for(filename)
            rescue SystemCallError => e
              raise IOError, "Cannot open file #{filename}: #{e.message}"
            rescue RuntimeError
              # Fall through to the pure-Ruby parser on engine error.
            end
          end
          data = read_header_file(filename)
          parse_data(data, filename)
        end

        # Parse header bytes directly
        #
        # @param data [String] Header file contents
        # @param filename [String, nil] Header path for reference
        # @return [Models::InstallShieldCabinet] Parsed cabinet
        def parse_data(data, filename = nil)
          if Native.available?
            begin
              return NativeFormatBridge.installshield_cabinet_from_bytes(data, filename)
            rescue RuntimeError
              # Fall through to the pure-Ruby parser on engine error.
            end
          end
          @data = data.dup.force_encoding(Encoding::BINARY)
          @cabinet = Models::InstallShieldCabinet.new(filename)
          @cabinet.volume_info = 0

          common = parse_common_header
          @major_version = determine_major_version(common.version.to_i)
          @cabinet.version = common.version.to_i
          @cabinet.major_version = @major_version
          @cabinet.volume_info = common.volume_info.to_i
          @cabinet.cab_descriptor_offset = common.cab_descriptor_offset.to_i
          @cabinet.cab_descriptor_size = common.cab_descriptor_size.to_i

          descriptor = parse_cab_descriptor(common)
          parse_file_table(descriptor)
          parse_directories(descriptor)
          parse_components(descriptor)
          parse_file_groups(descriptor)
          parse_files(descriptor)

          @cabinet
        end

        private

        # Read the whole header file
        #
        # @param filename [String] Path to the header
        # @return [String] Binary contents
        def read_header_file(filename)
          handle = @io_system.open(filename, Constants::MODE_READ)
          size = handle.size

          if size.zero?
            raise ParseError, "InstallShield header file is empty: #{filename}"
          end
          if size > MAX_HEADER_SIZE
            raise ParseError,
                  "InstallShield header file is too large (#{size} bytes, " \
                  "maximum #{MAX_HEADER_SIZE}): #{filename}"
          end

          data = handle.read(size)
          raise ParseError, "Failed to read InstallShield header file: #{filename}" if data.bytesize != size

          data
        ensure
          handle&.close
        end

        # Parse and validate the common header
        #
        # @return [Binary::InstallShieldStructures::CommonHeader]
        def parse_common_header
          if @data.bytesize < 20
            raise ParseError,
                  "InstallShield header is too small (#{@data.bytesize} bytes)"
          end

          common = Binary::InstallShieldStructures::CommonHeader.read(@data.byteslice(0, 20))

          unless Binary::InstallShieldStructures.valid_signature?(common.signature)
            raise ParseError,
                  "Invalid InstallShield signature: 0x#{common.signature.to_i.to_s(16)}"
          end

          common
        end

        # Convert the encoded version word to a major version
        #
        # InstallShield encodes versions differently depending on the high byte:
        # a high byte of 1 stores the major version in bits 12-15, while a high
        # byte of 2 or 4 stores the major version times 100 in the low 16 bits.
        # Unknown encodings, and every major version before 5, are rejected:
        # versions before 5 (including the pre-5 "Z"/"LZ" cabinets, whose header
        # word decodes to major version 0) use a different, unsupported
        # compression scheme.
        #
        # @param version [Integer] Encoded version word
        # @return [Integer] Effective major version
        # @raise [Omnizip::Formats::UnsupportedFormatError] if the version is unsupported
        def determine_major_version(version)
          major, recognized = decode_major_version(version)

          unless recognized
            raise UnsupportedFormatError,
                  "InstallShield header version word 0x#{version.to_s(16)} is " \
                  "not recognized; supported header versions are " \
                  "#{Constants::INSTALLSHIELD_MIN_MAJOR_VERSION} through " \
                  "#{Constants::INSTALLSHIELD_MAX_MAJOR_VERSION}"
          end

          min = Constants::INSTALLSHIELD_MIN_MAJOR_VERSION
          max = Constants::INSTALLSHIELD_MAX_MAJOR_VERSION

          if major < min
            raise UnsupportedFormatError,
                  "InstallShield header version #{major} is not supported; " \
                  "InstallShield 5 or later is required (versions before 5, " \
                  "including Z/LZ-compressed cabinets, are not supported)"
          end
          if major > max
            raise UnsupportedFormatError,
                  "InstallShield header version #{major} is not supported; " \
                  "InstallShield 2010 and later (header versions >= 20) are " \
                  "not supported"
          end

          major
        end

        # Decode a version word into a major version and a recognition flag
        #
        # @param version [Integer] Encoded version word
        # @return [Array(Integer, Boolean)] Major version and whether the
        #   encoding itself is known
        def decode_major_version(version)
          case version >> 24
          when 1
            [(version >> 12) & 0xF, true]
          when 2, 4
            value = version & 0xFFFF
            [value.zero? ? 0 : value / 100, true]
          else
            [0, false]
          end
        end

        # Parse the fixed cab descriptor
        #
        # @param common [Binary::InstallShieldStructures::CommonHeader] Common header
        # @return [Binary::InstallShieldStructures::CabDescriptor]
        def parse_cab_descriptor(common)
          if common.cab_descriptor_size.to_i.zero?
            raise ParseError,
                  "File contains no InstallShield cab descriptor; pass the " \
                  "header file (data1.hdr), not a data volume"
          end

          @desc_base = common.cab_descriptor_offset.to_i
          offset = common.cab_descriptor_offset.to_i
          required = Binary::InstallShieldStructures::CAB_DESCRIPTOR_FIXED_SIZE

          validate_range!(offset, required, "cab descriptor")
          descriptor = Binary::InstallShieldStructures::CabDescriptor.read(
            @data.byteslice(offset, required),
          )

          if descriptor.directory_count.to_i > MAX_DIRECTORY_COUNT
            raise ParseError,
                  "InstallShield directory count is too large: #{descriptor.directory_count}"
          end
          if descriptor.file_count.to_i > MAX_FILE_COUNT
            raise ParseError,
                  "InstallShield file count is too large: #{descriptor.file_count}"
          end

          descriptor
        end

        # Parse the directory + file offset table
        #
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [void]
        def parse_file_table(descriptor)
          @table_base = @desc_base + descriptor.file_table_offset.to_i
          count = descriptor.directory_count.to_i + descriptor.file_count.to_i

          if count.zero?
            raise ParseError, "InstallShield file table is empty"
          end

          bytes = count * 4
          validate_range!(@table_base, bytes, "file table")

          @table = @data.byteslice(@table_base, bytes).unpack("V*")
        end

        # Parse directory names
        #
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [void]
        def parse_directories(descriptor)
          @cabinet.directories = Array.new(descriptor.directory_count.to_i) do |index|
            offset = @table[index]
            offset.zero? ? "" : read_string(@table_base + offset)
          end
        end

        # Parse all component descriptors
        #
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [void]
        def parse_components(descriptor)
          descriptor.component_offsets.each do |offset|
            next if offset.to_i.zero?

            walk_offset_list(offset.to_i) do |entry|
              @cabinet.components << build_component(entry)
            end
          end
        end

        # Parse all file group descriptors
        #
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [void]
        def parse_file_groups(descriptor)
          descriptor.file_group_offsets.each do |offset|
            next if offset.to_i.zero?

            walk_offset_list(offset.to_i) do |entry|
              @cabinet.file_groups << build_file_group(entry)
            end
          end
        end

        # Parse every file descriptor and keep the valid ones
        #
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [void]
        def parse_files(descriptor)
          @cabinet.raw_file_count = descriptor.file_count.to_i

          descriptor.file_count.to_i.times do |index|
            file = build_file(index, descriptor)
            @cabinet.files << file if file&.valid?
          end
        end

        # Build one component from a linked-list entry
        #
        # @param entry [Binary::InstallShieldStructures::OffsetListEntry]
        # @return [Models::InstallShieldComponent]
        def build_component(entry)
          name = read_string(@desc_base + entry.name_offset.to_i)
          descriptor_offset = @desc_base + entry.descriptor_offset.to_i

          validate_range!(descriptor_offset, 4 + 0x6C + 6, "component descriptor")

          padding = @major_version <= 5 ? 0x6C : 0x6B
          record_class = @major_version <= 5 ? Binary::InstallShieldStructures::ComponentDescriptor5 : Binary::InstallShieldStructures::ComponentDescriptor6
          record = record_class.read(@data.byteslice(descriptor_offset, 4 + padding + 6))

          if record.file_group_count.to_i > Constants::INSTALLSHIELD_MAX_FILE_GROUP_COUNT
            raise ParseError,
                  "Component #{name.inspect} declares too many file groups: " \
                  "#{record.file_group_count}"
          end

          table_offset = @desc_base + record.file_group_table_offset.to_i
          names = Array.new(record.file_group_count.to_i) do |i|
            offset_offset = table_offset + (i * 4)
            validate_range!(offset_offset, 4, "file group name table")
            value = @data.byteslice(offset_offset, 4).unpack1("V")
            read_string(@desc_base + value)
          end

          Models::InstallShieldComponent.new(name, names)
        end

        # Build one file group from a linked-list entry
        #
        # @param entry [Binary::InstallShieldStructures::OffsetListEntry]
        # @return [Models::InstallShieldFileGroup]
        def build_file_group(entry)
          name = read_string(@desc_base + entry.name_offset.to_i)
          descriptor_offset = @desc_base + entry.descriptor_offset.to_i

          padding = @major_version <= 5 ? 0x48 : 0x12
          validate_range!(descriptor_offset, 4 + padding + 8, "file group descriptor")

          record_class = @major_version <= 5 ? Binary::InstallShieldStructures::FileGroupDescriptor5 : Binary::InstallShieldStructures::FileGroupDescriptor6
          record = record_class.read(@data.byteslice(descriptor_offset, 4 + padding + 8))

          Models::InstallShieldFileGroup.new(
            name,
            record.first_file.to_i,
            record.last_file.to_i,
          )
        end

        # Build one file descriptor
        #
        # @param index [Integer] File index
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [Models::InstallShieldFile, nil]
        def build_file(index, descriptor)
          if @major_version <= 5
            build_file_v5(index)
          else
            build_file_v6(index, descriptor)
          end
        end

        # Build a version-5 file descriptor
        #
        # @param index [Integer] File index
        # @return [Models::InstallShieldFile, nil]
        def build_file_v5(index)
          entry_offset = @table[descriptor_dir_count + index]
          return nil if entry_offset.zero?

          size = Constants::INSTALLSHIELD_FILE_DESCRIPTOR_SIZE_V5
          offset = @table_base + entry_offset
          validate_range!(offset, size, "file descriptor")

          record = Binary::InstallShieldStructures::FileDescriptor5.read(
            @data.byteslice(offset, size),
          )

          file = Models::InstallShieldFile.new(index)
          file.name_offset = record.name_offset.to_i
          file.directory_index = record.directory_index.to_i
          file.flags = record.flags.to_i
          file.expanded_size = record.expanded_size.to_i
          file.compressed_size = record.compressed_size.to_i
          file.data_offset = record.data_offset.to_i
          file.md5 = record.md5
          file.volume = 1
          file.link_previous = 0
          file.link_next = 0
          file.link_flags = Constants::INSTALLSHIELD_LINK_NONE

          apply_file_name(file)
          file
        end

        # Build a version-6+ file descriptor
        #
        # @param index [Integer] File index
        # @param descriptor [Binary::InstallShieldStructures::CabDescriptor]
        # @return [Models::InstallShieldFile, nil]
        def build_file_v6(index, descriptor)
          size = Constants::INSTALLSHIELD_FILE_DESCRIPTOR_SIZE_V6
          offset = @table_base + descriptor.file_table_offset2 + (index * size)
          validate_range!(offset, size, "file descriptor")

          record = Binary::InstallShieldStructures::FileDescriptor6.read(
            @data.byteslice(offset, size),
          )

          file = Models::InstallShieldFile.new(index)
          file.name_offset = record.name_offset.to_i
          file.directory_index = record.directory_index.to_i
          file.flags = record.flags.to_i
          file.expanded_size = record.expanded_size.to_i
          file.compressed_size = record.compressed_size.to_i
          file.data_offset = record.data_offset.to_i
          file.md5 = record.md5
          file.volume = record.volume.to_i
          file.link_previous = record.link_previous.to_i
          file.link_next = record.link_next.to_i
          file.link_flags = record.link_flags.to_i

          if file.valid? && file.volume.zero?
            raise ParseError,
                  "InstallShield file descriptor #{index} has an invalid volume number"
          end

          apply_file_name(file)
          file
        end

        # Resolve directory and file name strings
        #
        # @param file [Models::InstallShieldFile]
        # @return [void]
        def apply_file_name(file)
          return unless file.valid?
          return if file.name_offset.zero?

          if file.directory_index >= @cabinet.directories.size
            raise ParseError,
                  "InstallShield file descriptor #{file.index} references " \
                  "directory #{file.directory_index}, but only " \
                  "#{@cabinet.directories.size} directories exist"
          end

          file.directory = @cabinet.directories[file.directory_index]
          file.filename = read_string(@table_base + file.name_offset)
          file.name = if file.directory && !file.directory.empty?
                        "#{file.directory}\\#{file.filename}"
                      else
                        file.filename
                      end
        end

        # Walk a component or file group linked list
        #
        # @param start_offset [Integer] Offset of the first node, relative to descriptor
        # @yield [Binary::InstallShieldStructures::OffsetListEntry] Each node
        def walk_offset_list(start_offset)
          offset = start_offset
          visited = {}

          visited.default = false
          while offset.positive?
            if visited[offset]
              raise ParseError, "InstallShield offset list contains a cycle at 0x#{offset.to_s(16)}"
            end
            break if visited.size >= MAX_LIST_NODES

            visited[offset] = true

            offset_abs = @desc_base + offset
            validate_range!(offset_abs, 12, "offset list entry")
            entry = Binary::InstallShieldStructures::OffsetListEntry.read(
              @data.byteslice(offset_abs, 12),
            )
            yield entry

            offset = entry.next_offset.to_i
          end
        end

        # Read a NUL-terminated string
        #
        # @param offset [Integer] Absolute offset in the header
        # @return [String]
        def read_string(offset)
          if @major_version >= 17
            read_utf16_string(offset)
          else
            read_legacy_string(offset)
          end
        end

        # Read a legacy (non-Unicode) NUL-terminated string
        #
        # @param offset [Integer] Absolute offset
        # @return [String]
        def read_legacy_string(offset)
          validate_range!(offset, 1, "string")
          terminator = @data.index("\0", offset)

          if terminator.nil?
            raise ParseError, "Unterminated InstallShield string at 0x#{offset.to_s(16)}"
          end
          if terminator - offset > MAX_STRING_LENGTH
            raise ParseError, "InstallShield string at 0x#{offset.to_s(16)} is too long"
          end

          decode_legacy_bytes(@data.byteslice(offset, terminator - offset))
        end

        # Read a UTF-16LE double-NUL-terminated string
        #
        # @param offset [Integer] Absolute offset
        # @return [String]
        def read_utf16_string(offset)
          validate_range!(offset, 2, "UTF-16 string")
          chars = 0

          position = offset
          while position + 2 <= @data.bytesize
            value = @data.byteslice(position, 2).unpack1("v")
            break if value.zero?

            chars += 1
            if chars > MAX_STRING_LENGTH
              raise ParseError, "InstallShield UTF-16 string at 0x#{offset.to_s(16)} is too long"
            end

            position += 2
          end

          if position + 2 > @data.bytesize
            raise ParseError, "Unterminated InstallShield UTF-16 string at 0x#{offset.to_s(16)}"
          end

          bytes = @data.byteslice(offset, position - offset)
          bytes.dup.force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8)
        end

        # Decode a legacy byte string to UTF-8
        #
        # @param bytes [String] Raw bytes
        # @return [String]
        def decode_legacy_bytes(bytes)
          utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
          return utf8 if utf8.valid_encoding?

          begin
            bytes.dup.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8)
          rescue EncodingError
            bytes.dup.force_encoding(Encoding::BINARY)
          end
        end

        # Validate that a byte range lies inside the header data
        #
        # @param offset [Integer] Absolute offset
        # @param length [Integer] Length in bytes
        # @param what [String] Description for error messages
        # @return [void]
        def validate_range!(offset, length, what)
          if offset.negative? || length.negative? || offset + length > @data.bytesize
            raise ParseError,
                  "InstallShield #{what} is out of bounds " \
                  "(offset 0x#{offset.to_s(16)}, length #{length}, " \
                  "header size #{@data.bytesize})"
          end
        end

        # Number of directories recorded in the cab descriptor
        #
        # @return [Integer]
        def descriptor_dir_count
          @cabinet.directories.size
        end
      end
    end
  end
end
