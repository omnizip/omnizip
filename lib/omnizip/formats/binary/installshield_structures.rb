# frozen_string_literal: true

require "bindata"

module Omnizip
  module Formats
    module Binary
      # InstallShield 5+ cabinet file binary structures.
      #
      # An InstallShield InstallScript cabinet set consists of a header file
      # (data1.hdr) and one or more volume files (data1.cab, data2.cab, ...).
      # All records below are little-endian. The format is undocumented; field
      # layouts follow the unshield reference implementation (MIT).
      module InstallShieldStructures
        # Offset of the file group offset table inside the cab descriptor
        FILE_GROUP_OFFSETS_OFFSET = 0x3E

        # Offset of the component offset table inside the cab descriptor
        COMPONENT_OFFSETS_OFFSET = 0x15A

        # Size of the fixed portion of the cab descriptor
        CAB_DESCRIPTOR_FIXED_SIZE = 0x276

        # Common header present at the start of header files and volumes
        #
        # Structure (20 bytes):
        # - signature: 0x28635349 ("ISc(")
        # - version: encoded header version
        # - volume_info: volume set information
        # - cab_descriptor_offset: offset of the cab descriptor in the header file
        # - cab_descriptor_size: size of the cab descriptor (0 in volume files)
        class CommonHeader < BinData::Record
          endian :little

          uint32 :signature
          uint32 :version
          uint32 :volume_info
          uint32 :cab_descriptor_offset
          uint32 :cab_descriptor_size
        end

        # Fixed portion of the cab descriptor
        #
        # The remainder of the descriptor (file table, strings, descriptors)
        # is addressed by the offsets stored in these fields and is parsed by
        # Omnizip::Formats::InstallShield::Parser.
        class CabDescriptor < BinData::Record
          endian :little

          string :unknown0, length: 0x0C
          uint32 :file_table_offset
          uint32 :unknown1
          uint32 :file_table_size
          uint32 :file_table_size2
          uint32 :directory_count
          string :unknown2, length: 0x08
          uint32 :file_count
          uint32 :file_table_offset2
          string :unknown3, length: 0x0E

          array :file_group_offsets, type: :uint32, initial_length: 71
          array :component_offsets, type: :uint32, initial_length: 71
        end

        # One entry in a component or file group linked list
        class OffsetListEntry < BinData::Record
          endian :little

          uint32 :name_offset
          uint32 :descriptor_offset
          uint32 :next_offset
        end

        # Component descriptor (version 5 layout)
        class ComponentDescriptor5 < BinData::Record
          endian :little

          uint32 :name_offset
          string :unknown, length: 0x6C
          uint16 :file_group_count
          uint32 :file_group_table_offset
        end

        # Component descriptor (version 6+ layout)
        class ComponentDescriptor6 < BinData::Record
          endian :little

          uint32 :name_offset
          string :unknown, length: 0x6B
          uint16 :file_group_count
          uint32 :file_group_table_offset
        end

        # File group descriptor (version 5 layout)
        class FileGroupDescriptor5 < BinData::Record
          endian :little

          uint32 :name_offset
          string :unknown, length: 0x48
          int32 :first_file
          int32 :last_file
        end

        # File group descriptor (version 6+ layout)
        class FileGroupDescriptor6 < BinData::Record
          endian :little

          uint32 :name_offset
          string :unknown, length: 0x12
          int32 :first_file
          int32 :last_file
        end

        # File descriptor (version 5 layout, 0x3A bytes)
        class FileDescriptor5 < BinData::Record
          endian :little

          uint32 :name_offset
          uint16 :directory_index
          uint16 :unknown
          uint16 :flags
          uint32 :expanded_size
          uint32 :compressed_size
          string :unknown2, length: 0x14
          uint32 :data_offset
          string :md5, length: 0x10
        end

        # File descriptor (version 6+ layout, 0x57 bytes)
        class FileDescriptor6 < BinData::Record
          endian :little

          uint16 :flags
          uint64 :expanded_size
          uint64 :compressed_size
          uint64 :data_offset
          string :md5, length: 0x10
          string :unknown, length: 0x10
          uint32 :name_offset
          uint16 :directory_index
          string :unknown2, length: 0x0C
          uint32 :link_previous
          uint32 :link_next
          uint8 :link_flags
          uint16 :volume
        end

        # Volume header (version 5 layout, 40 bytes)
        class VolumeHeader5 < BinData::Record
          endian :little

          uint32 :data_offset
          uint32 :unknown
          uint32 :first_file_index
          uint32 :last_file_index
          uint32 :first_file_offset
          uint32 :first_file_size_expanded
          uint32 :first_file_size_compressed
          uint32 :last_file_offset
          uint32 :last_file_size_expanded
          uint32 :last_file_size_compressed
        end

        # Volume header (version 6+ layout, 64 bytes)
        class VolumeHeader6 < BinData::Record
          endian :little

          uint32 :data_offset
          uint32 :data_offset_high
          uint32 :first_file_index
          uint32 :last_file_index
          uint32 :first_file_offset
          uint32 :first_file_offset_high
          uint32 :first_file_size_expanded
          uint32 :first_file_size_expanded_high
          uint32 :first_file_size_compressed
          uint32 :first_file_size_compressed_high
          uint32 :last_file_offset
          uint32 :last_file_offset_high
          uint32 :last_file_size_expanded
          uint32 :last_file_size_expanded_high
          uint32 :last_file_size_compressed
          uint32 :last_file_size_compressed_high
        end

        class << self
          # Combine a low/high little-endian pair into a 64-bit integer
          #
          # @param low [Integer] Low 32 bits
          # @param high [Integer] High 32 bits
          # @return [Integer] Combined value
          def combine64(low, high)
            (high << 32) | low
          end

          # Check whether a signature is an InstallShield signature
          #
          # @param signature [Integer] Signature value
          # @return [Boolean]
          def valid_signature?(signature)
            signature == Constants::INSTALLSHIELD_SIGNATURE
          end
        end
      end
    end
  end
end
