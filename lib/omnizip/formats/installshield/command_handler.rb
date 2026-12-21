# frozen_string_literal: true

module Omnizip
  module Formats
    module InstallShield
      # Command handler for InstallShield 5+ cabinet sets
      #
      # Exposes the unified list/extract/info/test commands. Header parsing is
      # performed by the parser; extraction streams files from the data volumes.
      class CommandHandler < Commands::BaseCommandHandler
        # Extract all files from an InstallShield cabinet set
        #
        # @param file [String] Path to data1.hdr
        # @param output_dir [String] Output directory (default: current directory)
        # @param _options [Hash] Additional options (unused)
        # @return [void]
        def extract(file, output_dir = nil, _options = {})
          validate_file_exists(file)

          output_dir ||= "."
          output_dir = ensure_output_dir(output_dir)

          decompressor = Decompressor.new
          cabinet = decompressor.open(file)
          result = decompressor.extract_all(cabinet, output_dir)

          result[:failures].each do |failure|
            warn "ERROR: #{failure[:file].name}: #{failure[:error].message}"
          end

          puts "Extracted #{result[:extracted]} file(s) to #{output_dir}"

          if result[:failed].positive?
            raise Omnizip::Formats::Error,
                  "Failed to extract #{result[:failed]} of #{cabinet.files.size} file(s)"
          end
        end

        # Creating InstallShield cabinets is not supported
        #
        # @raise [Omnizip::Formats::UnsupportedFormatError] always
        def create(_output, _files = [], _options = {})
          raise UnsupportedFormatError,
                "Creating InstallShield cabinet files is not supported"
        end

        # Test all files by decompressing them without writing to disk
        #
        # @param file [String] Path to data1.hdr
        # @param options [Hash] Additional options (unused)
        def test(file, _options = {})
          validate_file_exists(file)

          puts "Testing #{file}..."

          decompressor = Decompressor.new
          cabinet = decompressor.open(file)
          result = decompressor.test_all(cabinet)

          result[:failures].each do |failure|
            warn "ERROR: #{failure[:file].name}: #{failure[:error].message}"
          end

          if result[:failed].positive?
            raise Omnizip::Formats::Error,
                  "Integrity check failed for #{result[:failed]} of #{cabinet.files.size} file(s)"
          end

          puts "OK: All #{result[:tested]} files passed integrity check"
        end

        private

        def decompressor_class
          Decompressor
        end

        # Print the cabinet listing
        def render_listing(session, file, _options)
          cabinet = session.archive

          puts "InstallShield Cabinet: #{file}"
          puts "Header version: #{cabinet.major_version} (encoded 0x#{cabinet.version.to_s(16)})"
          puts "Components: #{cabinet.components.size}, " \
               "File groups: #{cabinet.file_groups.size}, " \
               "Files: #{cabinet.files.size}"
          puts ""

          display_components(cabinet.components)
          display_file_groups(cabinet.file_groups)

          puts "Files:"
          cabinet.files.each do |entry|
            puts format(
              "  %10d  %10d  0x%04x  %-24s  %s",
              entry.expanded_size,
              entry.compressed_size,
              entry.flags,
              entry.flags_description,
              entry.name,
            )
          end
        end

        # Print detailed cabinet information
        def render_info(session, file)
          cabinet = session.archive

          puts "InstallShield Cabinet Information"
          puts "=" * 50
          puts "Filename: #{file}"
          puts "Header version: #{cabinet.major_version} (encoded 0x#{cabinet.version.to_s(16)})"
          puts "Volume info: 0x#{cabinet.volume_info.to_s(16)}"
          puts "Components: #{cabinet.components.size}"
          puts "File groups: #{cabinet.file_groups.size}"
          puts "Files: #{cabinet.files.size}"
          puts "Total expanded size: #{cabinet.total_size} bytes"
          puts ""

          display_components(cabinet.components)
          display_file_groups(cabinet.file_groups)

          puts "Directories:"
          cabinet.directories.each_with_index do |name, index|
            puts "  [#{index}] #{name}"
          end
          puts ""

          puts "Files:"
          cabinet.files.each do |entry|
            puts "  #{entry.name}"
            puts "    Size: #{entry.expanded_size} bytes"
            puts "    Compressed: #{entry.compressed_size} bytes"
            puts "    Compression: #{entry.compression_name}"
            puts "    Flags: 0x#{entry.flags.to_s(16).rjust(4, '0')} (#{entry.flags_description})"
            puts "    Volume: #{entry.volume}"
          end
        end

        # Print components
        def display_components(components)
          puts "Components:"
          components.each_with_index do |component, index|
            puts "  [#{index}] #{component.name}"
            component.file_group_names.each do |name|
              puts "      file group: #{name}"
            end
          end
          puts ""
        end

        # Print file groups
        def display_file_groups(groups)
          puts "File groups:"
          groups.each_with_index do |group, index|
            puts "  [#{index}] #{group.name} (files #{group.first_file}..#{group.last_file})"
          end
          puts ""
        end
      end
    end
  end
end
