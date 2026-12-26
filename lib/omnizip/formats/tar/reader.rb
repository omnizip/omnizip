# frozen_string_literal: true

require "fileutils"

module Omnizip
  module Formats
    module Tar
      # TAR archive reader
      #
      # Reads and extracts TAR archives
      class Reader
        include Omnizip::Formats::Tar::Constants

        attr_reader :file_path, :entries

        # Initialize TAR reader
        #
        # @param file_path [String] Path to TAR archive
        def initialize(file_path)
          @file_path = file_path
          @entries = []
          @file = nil
        end

        # Read TAR archive and parse all entries
        #
        # @return [self] Returns self for method chaining
        def read
          File.open(@file_path, "rb") do |file|
            @file = file
            parse_entries
          end
          self
        end

        # Extract all entries to a directory
        #
        # @param output_dir [String] Output directory path
        def extract_all(output_dir)
          read unless @entries.any?

          FileUtils.mkdir_p(output_dir)

          @entries.each do |entry|
            extract_entry(entry, output_dir)
          end
        end

        # Extract a specific entry
        #
        # @param entry [Entry] Entry to extract
        # @param output_dir [String] Output directory
        def extract_entry(entry, output_dir)
          full_path = File.join(output_dir, entry.full_name)

          if entry.directory?
            FileUtils.mkdir_p(full_path)
          elsif entry.file?
            FileUtils.mkdir_p(File.dirname(full_path))
            data = Omnizip::Backends.archive_read_entry(
              @file_path, entry.full_name
            ) || entry.data
            File.binwrite(full_path, data)
            File.chmod(entry.mode, full_path) if entry.mode
            File.utime(entry.mtime, entry.mtime, full_path) if entry.mtime
          elsif entry.symlink?
            FileUtils.mkdir_p(File.dirname(full_path))
            File.symlink(entry.linkname, full_path)
          end
        end

        # List all entries
        #
        # @return [Array<Entry>] List of entries
        def list_entries
          read unless @entries.any?
          @entries
        end

        # Open TAR archive and yield reader
        #
        # @param file_path [String] Path to TAR archive
        # @yield [Reader] Reader instance
        def self.open(file_path)
          reader = new(file_path)
          reader.read
          yield reader if block_given?
          reader
        end

        private

        # Parse all entries from TAR archive
        def parse_entries
          @entries = []
          # Pending overrides from GNU 'L'/'K' and pax 'x' headers; they
          # describe the next real entry and are consumed with it (#231).
          pending_long_name = nil
          pending_long_link = nil
          pending_pax_path = nil

          loop do
            header_data = @file.read(HEADER_SIZE)
            break if header_data.nil? || header_data.bytesize < HEADER_SIZE

            entry = Header.parse(header_data)
            break if entry.nil?

            data = read_entry_body(entry)

            case entry.typeflag
            when TYPE_GNU_LONGNAME
              pending_long_name = c_string(data)
              next
            when TYPE_GNU_LONGLINK
              pending_long_link = c_string(data)
              next
            when TYPE_EXTENDED
              parse_pax_records(data).each do |key, value|
                case key
                when "path" then pending_pax_path = value
                when "linkpath" then pending_long_link = value
                end
              end
              next
            when TYPE_GLOBAL_EXTENDED
              # Global extended headers carry defaults only; ignored, as in
              # the Rust reader.
              next
            end

            # pax records override GNU long names, matching the Rust reader.
            if pending_long_name
              entry.name = pending_long_name
              if entry.directory? && !entry.name.end_with?("/")
                entry.name += "/"
              end
            end
            entry.name = pending_pax_path if pending_pax_path
            if pending_long_link && (entry.symlink? || entry.typeflag == TYPE_HARD_LINK)
              entry.linkname = pending_long_link
            end
            pending_long_name = nil
            pending_long_link = nil
            pending_pax_path = nil

            entry.data = data if entry.size.positive?
            @entries << entry
          end
        end

        # Read an entry's body and skip to the next block boundary.
        #
        # @param entry [Entry] Parsed header
        # @return [String, nil] Entry body bytes, or nil for empty entries
        def read_entry_body(entry)
          return nil unless entry.size.positive?

          data = @file.read(entry.size)
          remainder = entry.size % BLOCK_SIZE
          @file.read(BLOCK_SIZE - remainder) if remainder.positive?
          data
        end

        # Strip a GNU long-name body at its NUL terminator and decode it.
        def c_string(data)
          raw = data.to_s.b
          nul = raw.index("\0")
          raw = raw.byteslice(0, nul) if nul
          text = raw.force_encoding(Encoding::UTF_8)
          text.valid_encoding? ? text : text.scrub
        end

        # Parse pax extended-header records: "<len> <key>=<value>\n".
        #
        # The length counts the digits, the space, the record and the
        # trailing newline. Values are everything after the first '='
        # with the newline stripped (mirrors the Rust reader, #914).
        def parse_pax_records(data)
          records = {}
          rest = data.to_s.b
          while (space = rest.index(" "))
            length = rest.byteslice(0, space).strip
            break unless length.match?(/\A\d+\z/)

            len = length.to_i
            break if len <= 0 || len > rest.bytesize

            record = rest.byteslice(space + 1, len - space - 1)
            rest = rest.byteslice(len, rest.bytesize - len) || "".b
            eq = record.index("=")
            next unless eq

            key = record.byteslice(0, eq).force_encoding(Encoding::UTF_8)
            value = record.byteslice(eq + 1, record.bytesize - eq - 1)
            value = value.byteslice(0, value.bytesize - 1) if value&.end_with?("\n")
            value = value.to_s.force_encoding(Encoding::UTF_8)
            records[key] = value.valid_encoding? ? value : value.scrub
          end
          records
        end
      end
    end
  end
end
