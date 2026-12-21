# frozen_string_literal: true

module Omnizip
  module Formats
    module InstallShield
      # VolumeReader streams one file's bytes across the cabinet volumes
      #
      # The reader mirrors the reference implementation's volume traversal:
      # a file descriptor names the volume it starts in, and split files use
      # the volume header's first/last file offset and size fields instead of
      # the descriptor's global offset. Bytes are deobfuscated on the fly when
      # the file carries the obfuscated flag.
      class VolumeReader
        # Guard against crafted headers that would loop through volumes forever
        MAX_VOLUMES = 10_000

        # Amount of data read from a volume in one call
        DEFAULT_CHUNK_SIZE = 64 * 1024

        # Value unshield uses to mark "no last file" in a volume header
        NO_LAST_FILE_OFFSET = 0x7FFFFFFF

        attr_reader :volume_index, :volume_header

        # One open cabinet volume
        class Volume
          attr_reader :index, :path, :handle, :size

          # Initialize a volume
          #
          # @param index [Integer] One-based volume number
          # @param path [String] Resolved path
          # @param handle [System::FileHandle] Open handle
          # @param size [Integer] File size
          def initialize(index, path, handle, size)
            @index = index
            @path = path
            @handle = handle
            @size = size
          end

          # Read bytes from the current position
          #
          # @param bytes [Integer] Number of bytes
          # @return [String]
          def read(bytes)
            @handle.read(bytes)
          end

          # Seek to an absolute offset
          #
          # @param offset [Integer] Offset
          # @return [Integer]
          def seek(offset)
            @handle.seek(offset, Constants::SEEK_START)
          end

          # Close the volume
          def close
            @handle.close
          end
        end

        # Initialize a reader for one file
        #
        # @param cabinet [Models::InstallShieldCabinet] Parsed cabinet
        # @param file [Models::InstallShieldFile] File to read
        # @param io_system [System::IOSystem, nil] I/O system for reading
        def initialize(cabinet, file, io_system = nil)
          @cabinet = cabinet
          @file = file
          @io_system = io_system || System::IOSystem.new
          @volume = nil
          @volume_header = nil
          @volume_index = file.volume
          @volume_bytes_left = 0
          @obfuscation_offset = 0
          @closed = false

          open_initial_volume
        end

        # Read exactly the requested number of bytes
        #
        # @param bytes [Integer] Number of bytes
        # @return [String] Binary data
        def read_exact(bytes)
          raise ArgumentError, "InstallShield read size must be positive" unless bytes.positive?

          data = String.new(encoding: Encoding::BINARY)
          data << read_from_current_volume(bytes - data.bytesize) while data.bytesize < bytes
          data
        end

        # Stream a byte range in chunks
        #
        # @param total [Integer] Total number of bytes to stream
        # @param chunk_size [Integer] Maximum chunk size
        # @yield [String] Chunk of bytes
        def each_bytes(total, chunk_size = DEFAULT_CHUNK_SIZE)
          remaining = total
          while remaining.positive?
            ensure_volume_data
            amount = [remaining, chunk_size, @volume_bytes_left].min
            chunk = read_from_volume(amount)
            yield deobfuscate(chunk)
            @volume_bytes_left -= chunk.bytesize
            remaining -= chunk.bytesize
          end
        end

        # Whether the file has been fully consumed
        #
        # @return [Boolean]
        def end_of_file?
          @volume.nil? && @closed
        end

        # Close the current volume
        def close
          @volume&.close
          @volume = nil
          @closed = true
        end

        private

        # Open the starting volume, skipping volumes that cannot contain the file
        def open_initial_volume
          attempts = 0

          loop do
            attempts += 1
            if attempts > MAX_VOLUMES
              raise ParseError, "InstallShield volume chain is too long for file #{@file.index}"
            end

            open_volume(@volume_index)
            break unless skip_volume_for_file?

            @volume_index += 1
          end
        end

        # Whether a version-5 volume ends before this file
        #
        # @return [Boolean]
        def skip_volume_for_file?
          @cabinet.major_version <= 5 &&
            @file.index > last_file_index(@volume_header)
        end

        # Open one volume and position it at the file's data
        #
        # @param index [Integer] One-based volume number
        def open_volume(index)
          @volume&.close
          @volume = nil

          path = @cabinet.volume_path(index)
          handle = @io_system.open(path, Constants::MODE_READ)
          size = handle.size

          common_data = handle.read(20)
          if common_data.bytesize < 20
            raise ParseError, "InstallShield volume #{index} is too small: #{path}"
          end

          common = Binary::InstallShieldStructures::CommonHeader.read(common_data)
          unless Binary::InstallShieldStructures.valid_signature?(common.signature)
            raise ParseError,
                  "Invalid InstallShield signature in volume #{index}: #{path}"
          end

          @volume_header = read_volume_header(handle, index, path)

          @volume = Volume.new(index, path, handle, size)
          @volume_index = index

          infer_split_for_v5(@volume_header)
          position_volume
        rescue StandardError
          handle&.close
          @volume = nil
          raise
        end

        # Read and parse the volume-specific header
        #
        # @param handle [System::FileHandle] Open volume handle
        # @param index [Integer] Volume number
        # @param path [String] Volume path
        # @return [Binary::InstallShieldStructures::VolumeHeader5, VolumeHeader6]
        def read_volume_header(handle, index, path)
          v5 = @cabinet.major_version <= 5
          size = if v5
                   Constants::INSTALLSHIELD_VOLUME_HEADER_SIZE_V5
                 else
                   Constants::INSTALLSHIELD_VOLUME_HEADER_SIZE_V6
                 end

          data = handle.read(size)
          if data.bytesize < size
            raise ParseError, "InstallShield volume #{index} has a truncated header: #{path}"
          end

          if v5
            Binary::InstallShieldStructures::VolumeHeader5.read(data)
          else
            Binary::InstallShieldStructures::VolumeHeader6.read(data)
          end
        end

        # Detect split files in version-5 volume sets
        #
        # Version-5 descriptors have no explicit split flag; the reference
        # implementation infers it from the volume header's first/last file
        # sizes when they differ from the descriptor's compressed size.
        #
        # @param header [Object] Parsed volume header
        def infer_split_for_v5(header)
          return unless @cabinet.major_version <= 5
          return if @file.split?

          last_in_volume =
            @file.index < @cabinet.raw_file_count - 1 &&
            @file.index == last_file_index(header) &&
            last_file_size_compressed(header) != @file.compressed_size
          first_in_volume =
            @file.index.positive? &&
            @file.index == first_file_index(header) &&
            first_file_size_compressed(header) != @file.compressed_size

          return unless last_in_volume || first_in_volume

          @file.flags |= Constants::INSTALLSHIELD_FILE_SPLIT
        end

        # Position the current volume at the portion belonging to this file
        def position_volume
          if @file.split?
            data_offset, expanded, compressed = split_portion
          else
            data_offset = @file.data_offset
            expanded = @file.expanded_size
            compressed = @file.compressed_size
          end

          bytes = @file.compressed? ? compressed : expanded

          if bytes.negative? || data_offset > @volume.size || data_offset + bytes > @volume.size
            raise ParseError,
                  "InstallShield file #{@file.index} data range is out of bounds " \
                  "in volume #{@volume.index}: offset 0x#{data_offset.to_s(16)}, " \
                  "size #{bytes}, volume size #{@volume.size}"
          end
          if bytes.positive? && data_offset >= @volume.size
            raise ParseError,
                  "InstallShield file #{@file.index} has no data in volume #{@volume.index}"
          end

          @volume.seek(data_offset)
          @volume_bytes_left = bytes
        end

        # Resolve the split-file portion in the current volume
        #
        # @return [Array(Integer, Integer, Integer)] offset, expanded, compressed
        def split_portion
          header = @volume_header

          if @file.index == last_file_index(header) &&
              last_file_offset(header) != NO_LAST_FILE_OFFSET
            [last_file_offset(header), last_file_size_expanded(header), last_file_size_compressed(header)]
          elsif @file.index == first_file_index(header)
            [first_file_offset(header), first_file_size_expanded(header), first_file_size_compressed(header)]
          else
            raise ParseError,
                  "InstallShield file #{@file.index} is marked split but is neither " \
                  "the first nor the last file in volume #{@volume.index}"
          end
        end

        # Ensure the current volume has bytes left, advancing when exhausted
        def ensure_volume_data
          return if @volume && @volume_bytes_left.positive?

          if @volume.nil?
            raise ParseError, "InstallShield volume reader is closed for file #{@file.index}"
          end

          open_volume(@volume_index + 1)

          return if @volume_bytes_left.positive?

          raise ParseError,
                "InstallShield file #{@file.index} has no data in volume #{@volume.index}"
        end

        # Read a bounded amount from the current volume
        #
        # @param bytes [Integer] Number of bytes
        # @return [String]
        def read_from_volume(bytes)
          data = @volume.read(bytes)
          if data.bytesize != bytes
            raise ParseError,
                  "Unexpected end of InstallShield volume #{@volume.index}: " \
                  "expected #{bytes} bytes, got #{data.bytesize}"
          end

          data
        end

        # Read the requested amount, switching volumes when needed
        #
        # @param bytes [Integer] Number of bytes still required
        # @return [String]
        def read_from_current_volume(bytes)
          ensure_volume_data
          amount = [bytes, @volume_bytes_left].min
          chunk = read_from_volume(amount)
          @volume_bytes_left -= chunk.bytesize
          deobfuscate(chunk)
        end

        # Apply the InstallShield byte transform to a chunk
        #
        # @param data [String] Raw bytes
        # @return [String] Transformed bytes
        def deobfuscate(data)
          return data unless @file.obfuscated?

          result = data.dup.force_encoding(Encoding::BINARY)
          seed = @obfuscation_offset

          result.bytesize.times do |i|
            value = result.getbyte(i) ^ 0xD5
            value = ((value >> 2) | ((value << 6) & 0xFF)) & 0xFF
            value = (value - (seed % 0x47)) & 0xFF
            result.setbyte(i, value)
            seed += 1
          end

          @obfuscation_offset = seed
          result
        end

        # First file index recorded in a volume header
        def first_file_index(header)
          header.first_file_index
        end

        # Last file index recorded in a volume header
        def last_file_index(header)
          header.last_file_index
        end

        # First file offset (64-bit aware)
        def first_file_offset(header)
          return header.first_file_offset unless v6_volume_header?(header)

          combine(header.first_file_offset, header.first_file_offset_high)
        end

        # Last file offset (64-bit aware)
        def last_file_offset(header)
          value = if v6_volume_header?(header)
                    combine(header.last_file_offset, header.last_file_offset_high)
                  else
                    header.last_file_offset
                  end
          value.zero? ? NO_LAST_FILE_OFFSET : value
        end

        # First file expanded size (64-bit aware)
        def first_file_size_expanded(header)
          return header.first_file_size_expanded unless v6_volume_header?(header)

          combine(header.first_file_size_expanded, header.first_file_size_expanded_high)
        end

        # First file compressed size (64-bit aware)
        def first_file_size_compressed(header)
          return header.first_file_size_compressed unless v6_volume_header?(header)

          combine(header.first_file_size_compressed, header.first_file_size_compressed_high)
        end

        # Last file expanded size (64-bit aware)
        def last_file_size_expanded(header)
          return header.last_file_size_expanded unless v6_volume_header?(header)

          combine(header.last_file_size_expanded, header.last_file_size_expanded_high)
        end

        # Last file compressed size (64-bit aware)
        def last_file_size_compressed(header)
          return header.last_file_size_compressed unless v6_volume_header?(header)

          combine(header.last_file_size_compressed, header.last_file_size_compressed_high)
        end

        # Whether a parsed volume header uses the version-6+ layout
        #
        # @param header [Object] Parsed volume header
        # @return [Boolean]
        def v6_volume_header?(header)
          header.is_a?(Binary::InstallShieldStructures::VolumeHeader6)
        end

        # Combine a low/high 32-bit pair
        def combine(low, high)
          high ||= 0
          (high << 32) | low
        end
      end
    end
  end
end
