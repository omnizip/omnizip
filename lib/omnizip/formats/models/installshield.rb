# frozen_string_literal: true

module Omnizip
  module Formats
    module Models
      # InstallShieldCabinet represents a parsed InstallShield 5+ cabinet set
      #
      # The cabinet set is described by a header file (usually data1.hdr) and
      # stored in one or more volume files (data1.cab, data2.cab, ...). This
      # object holds the header metadata; volume files are opened lazily during
      # extraction.
      class InstallShieldCabinet
        attr_accessor :header_path, :version, :major_version, :volume_info,
                      :cab_descriptor_offset, :cab_descriptor_size,
                      :directories, :components, :file_groups, :files,
                      :raw_file_count, :native_cabinet

        # Initialize a cabinet
        #
        # @param header_path [String, nil] Path to the header file
        def initialize(header_path = nil)
          @header_path = header_path
          @version = 0
          @major_version = 0
          @volume_info = 0
          @cab_descriptor_offset = 0
          @cab_descriptor_size = 0
          @directories = []
          @components = []
          @file_groups = []
          @files = []
          @raw_file_count = 0
        end

        # Number of valid files
        #
        # @return [Integer]
        def file_count
          @files.size
        end

        # Total expanded size of all valid files
        #
        # @return [Integer]
        def total_size
          @files.sum { |file| file.expanded_size.to_i }
        end

        # Get a directory name by index
        #
        # @param index [Integer] Directory index
        # @return [String, nil]
        def directory_name(index)
          @directories[index]
        end

        # Files that are valid but not covered by any file group
        #
        # These are the cabinet's common data items.
        #
        # @return [Array<InstallShieldFile>]
        def common_data_files
          @files.reject { |file| file_groups.any? { |group| group.includes?(file.index) } }
        end

        # File group names
        #
        # @return [Array<String>]
        def file_group_names
          @file_groups.map(&:name)
        end

        # Component names
        #
        # @return [Array<String>]
        def component_names
          @components.map(&:name)
        end

        # Directory containing the header file
        #
        # @return [String]
        def directory
          @header_path ? ::File.dirname(@header_path) : "."
        end

        # Base name used to derive volume file names
        #
        # "data1.hdr" yields "data"; volumes are then data1.cab, data2.cab, ...
        #
        # @return [String]
        def volume_prefix
          base = ::File.basename(@header_path || "data1.hdr")
          index = base.index(/[.\d]/) || base.length
          prefix = base[0...index]
          prefix.empty? ? ::File.basename(base, ".*") : prefix
        end

        # Expected path of a volume, resolving case-insensitive file names
        #
        # @param index [Integer] One-based volume number
        # @return [String] Existing path
        # @raise [Omnizip::Formats::IOError] if the volume does not exist
        def volume_path(index)
          name = "#{volume_prefix}#{index}.cab"
          expected = ::File.join(directory, name)
          return expected if ::File.exist?(expected)

          actual = find_case_insensitive(name)
          return actual if actual

          raise IOError, "InstallShield volume not found: #{expected}"
        end

        # Number of volumes that currently exist for this set
        #
        # @return [Integer]
        def volume_count
          count = 0
          count += 1 while volume_exists?(count + 1)
          count
        end

        # Check whether a volume exists
        #
        # @param index [Integer] One-based volume number
        # @return [Boolean]
        def volume_exists?(index)
          name = "#{volume_prefix}#{index}.cab"
          ::File.exist?(::File.join(directory, name)) ||
            !find_case_insensitive(name).nil?
        end

        # Human-readable summary
        #
        # @return [String]
        def to_s
          "#{@header_path} (version #{@major_version}, " \
            "#{components.size} components, #{file_groups.size} file groups, " \
            "#{files.size} files)"
        end

        private

        # Find a file in the cabinet directory matching name case-insensitively
        #
        # @param name [String] File name to find
        # @return [String, nil]
        def find_case_insensitive(name)
          target = name.downcase
          entries = ::Dir.entries(directory)
          match = entries.find { |entry| entry.downcase == target }
          match ? ::File.join(directory, match) : nil
        rescue SystemCallError
          nil
        end
      end

      # InstallShieldComponent describes one install component
      class InstallShieldComponent
        attr_accessor :name, :file_group_names

        # Initialize a component
        #
        # @param name [String] Component name
        # @param file_group_names [Array<String>] File groups owned by the component
        def initialize(name = nil, file_group_names = [])
          @name = name
          @file_group_names = file_group_names
        end

        # Human-readable summary
        #
        # @return [String]
        def to_s
          "#{@name} (#{@file_group_names.size} file groups)"
        end
      end

      # InstallShieldFileGroup describes a range of files in the file table
      class InstallShieldFileGroup
        attr_accessor :name, :first_file, :last_file

        # Initialize a file group
        #
        # @param name [String] File group name
        # @param first_file [Integer] First file index
        # @param last_file [Integer] Last file index
        def initialize(name = nil, first_file = -1, last_file = -1)
          @name = name
          @first_file = first_file
          @last_file = last_file
        end

        # Check whether the group has a file range
        #
        # @return [Boolean]
        def empty?
          @first_file.negative? || @last_file.negative?
        end

        # Number of files in the range
        #
        # @return [Integer]
        def file_count
          return 0 if empty?

          [@last_file - @first_file + 1, 0].max
        end

        # Check whether a file index falls inside the group
        #
        # @param index [Integer] File index
        # @return [Boolean]
        def includes?(index)
          !empty? && index >= @first_file && index <= @last_file
        end

        # Human-readable summary
        #
        # @return [String]
        def to_s
          "#{@name} (files #{@first_file}..#{@last_file})"
        end
      end

      # InstallShieldFile describes one file in an InstallShield cabinet set
      class InstallShieldFile
        attr_accessor :index, :name, :filename, :directory, :directory_index,
                      :name_offset, :flags, :expanded_size, :compressed_size,
                      :data_offset, :md5, :volume, :link_previous, :link_next,
                      :link_flags

        # Caller-supplied compression override (see #compression_type)
        attr_writer :compression_type

        alias size expanded_size
        alias size= expanded_size=
        alias length expanded_size
        alias attributes flags

        # Initialize a file
        #
        # @param index [Integer] File index in the header table
        def initialize(index = 0)
          @index = index
          @name = nil
          @filename = nil
          @directory = nil
          @directory_index = 0
          @name_offset = 0
          @flags = 0
          @expanded_size = 0
          @compressed_size = 0
          @data_offset = 0
          @md5 = nil
          @volume = 1
          @link_previous = 0
          @link_next = 0
          @link_flags = 0
          @compression_type = nil
        end

        # Whether the file is split across volumes
        #
        # @return [Boolean]
        def split?
          @flags.anybits?(Constants::INSTALLSHIELD_FILE_SPLIT)
        end

        # Whether the file data is obfuscated
        #
        # @return [Boolean]
        def obfuscated?
          @flags.anybits?(Constants::INSTALLSHIELD_FILE_OBFUSCATED)
        end

        # Whether the file data is compressed
        #
        # @return [Boolean]
        def compressed?
          @flags.anybits?(Constants::INSTALLSHIELD_FILE_COMPRESSED)
        end

        # Whether the descriptor is marked invalid
        #
        # @return [Boolean]
        def invalid?
          @flags.anybits?(Constants::INSTALLSHIELD_FILE_INVALID)
        end

        # Whether the descriptor references usable data
        #
        # @return [Boolean]
        def valid?
          !invalid? && @name_offset.positive? && @data_offset.positive?
        end

        # Whether this entry points at another file's data
        #
        # @return [Boolean]
        def linked?
          @link_flags.anybits?(Constants::INSTALLSHIELD_LINK_PREV)
        end

        # Compression type used to store this file
        #
        # InstallShield's native compressed representation is a sequence of
        # length-prefixed raw DEFLATE chunks, which this library classifies as
        # MSZIP (type 1). LZX (type 2) is accepted when requested explicitly.
        #
        # @return [Integer]
        def compression_type
          @compression_type || default_compression_type
        end

        # Name of the compression type
        #
        # @return [String]
        def compression_name
          case compression_type
          when Constants::INSTALLSHIELD_COMP_STORED then "stored"
          when Constants::INSTALLSHIELD_COMP_MSZIP then "mszip"
          when Constants::INSTALLSHIELD_COMP_LZX then "lzx"
          else "unknown"
          end
        end

        # File flags as a comma-separated description
        #
        # @return [String]
        def flags_description
          names = []
          names << "split" if split?
          names << "obfuscated" if obfuscated?
          names << "compressed" if compressed?
          names << "invalid" if invalid?
          names.empty? ? "none" : names.join(", ")
        end

        # Modification time is not stored in InstallShield headers
        #
        # @return [nil]
        def datetime
          nil
        end

        # Modification date is not stored in InstallShield headers
        def date; end

        # Modification time is not stored in InstallShield headers
        def time; end

        # Human-readable summary
        #
        # @return [String]
        def to_s
          "#{@name} (#{@expanded_size} bytes)"
        end

        private

        def default_compression_type
          if compressed?
            Constants::INSTALLSHIELD_COMP_MSZIP
          else
            Constants::INSTALLSHIELD_COMP_STORED
          end
        end
      end
    end
  end
end
