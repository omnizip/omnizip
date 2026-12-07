# frozen_string: true

require "tmpdir"

module Omnizip
  module ArchiveHandlers
    # Adapter for the XAR archive format: creation (gzip/STORE),
    # extraction, listing and entry reads. Creation routes the STORE
    # case through the Rust writer when the loaded cdylib has the
    # `ozip_xar_writer_*` symbols (macOS `.pkg` needs every entry
    # stored); otherwise it stays on the pure-Ruby writer.
    class XarHandler
      # Writer options the handler forwards to Formats::Xar.
      XAR_WRITE_OPTIONS = %i[
        compression compression_level toc_checksum file_checksum
      ].freeze
      private_constant :XAR_WRITE_OPTIONS

      # The cross-format STORE vocabulary (the RAR handler's
      # +compression: :store+): accepted as a Symbol or String.
      STORE_COMPRESSION = "store".freeze
      def create(path, compression: nil, **options, &block)
        entries = EntrySet.new
        block&.call(WriterProxy.new(entries))

        if store?(compression)
          bytes = Omnizip::Backends.archive_write_xar(entries.rust_entries)
          if bytes
            File.binwrite(path, bytes)
            return path
          end
        end

        write_options = options.slice(*XAR_WRITE_OPTIONS)
        write_options[:compression] = compression if compression
        Omnizip::Formats::Xar.create(path, **write_options) do |writer|
          entries.write_to(writer)
        end
        path
      end

      def extract_to(path, output_dir, **_)
        Omnizip::Formats::Xar.extract(path, output_dir)
        Dir.glob(File.join(output_dir, "**", "*"))
          .select { |f| File.file?(f) }
      end

      def list(path, details: false, **_)
        unless details
          tier_names = Omnizip::Backends.archive_entry_names(path)
          return tier_names if tier_names
        end

        entries = Omnizip::Formats::Xar.list(path)
        if details
          entries.map do |e|
            { name: e.name, size: e.size,
              directory: false }
          end
        else
          entries.map(&:name)
        end
      end

      def read_entry(path, entry_name, **_)
        tier = Omnizip::Backends.archive_read_entry(path, entry_name)
        return tier unless tier.nil?

        Dir.mktmpdir("omnizip-xar-entry") do |dir|
          Omnizip::Formats::Xar.extract(path, dir)
          dest = File.join(dir, entry_name)
          raise Errno::ENOENT, "Entry not found: #{entry_name}" unless
            File.exist?(dest)

          File.binread(dest)
        end
      end

      private

      def store?(compression)
        compression.to_s.casecmp(STORE_COMPRESSION).zero?
      end

      # Translates the generic +add(name, source_path)+ /
      # +add_data(name, data)+ / +add_directory(name)+ interface into
      # a staged entry list, so the same build feeds either the Rust
      # writer (STORE) or the pure-Ruby writer (every other case).
      class WriterProxy
        def initialize(entries)
          @entries = entries
        end

        def add(name, source_path = nil)
          @entries.add(name, source_path)
        end

        def add_data(name, data)
          @entries.add_data(name, data)
        end

        def add_directory(name)
          @entries.add_directory(name)
        end
      end

      # The staged entry list shared by both writers.
      class EntrySet
        Entry = Struct.new(:name, :kind, :source_path, :data, :mode, :mtime,
                           keyword_init: true)

        def initialize
          @entries = []
        end

        def add(name, source_path = nil)
          name = name.chomp("/")
          if source_path
            stat = File.stat(source_path)
            @entries << Entry.new(name: name, kind: :file, source_path: source_path,
                                  mode: stat.mode & 0o7777, mtime: stat.mtime)
          else
            add_directory(name)
          end
        end

        def add_data(name, data, mode: 0o644, mtime: Time.now)
          @entries << Entry.new(name: name.chomp("/"), kind: :file, data: data,
                                mode: mode, mtime: mtime)
        end

        def add_directory(name)
          @entries << Entry.new(name: name.chomp("/"), kind: :directory,
                                mode: 0o755, mtime: Time.now)
        end

        # Materialize file bodies for the Rust writer (it takes bytes,
        # not paths). Directories need no data.
        def rust_entries
          @entries.map do |entry|
            Omnizip::Implementations::Rust::Archive::XarEntry.new(
              name: entry.name,
              kind: entry.kind,
              data: entry.kind == :file ? (entry.data || File.binread(entry.source_path)) : nil,
            )
          end
        end

        # Feed the pure-Ruby writer, preserving on-disk metadata for
        # file sources (add_file stats; add_data cannot).
        def write_to(writer)
          @entries.each do |entry|
            if entry.kind == :directory
              writer.add_entry(Omnizip::Formats::Xar::Entry.new(
                                 entry.name,
                                 type: Omnizip::Formats::Xar::Constants::TYPE_DIRECTORY,
                                 mode: entry.mode,
                                 mtime: entry.mtime,
                               ))
            elsif entry.source_path
              writer.add_file(entry.source_path, entry.name)
            else
              writer.add_data(entry.name, entry.data, mode: entry.mode, mtime: entry.mtime)
            end
          end
        end
      end
    end
  end
end

Omnizip::ArchiveHandler.register(:xar, Omnizip::ArchiveHandlers::XarHandler.new)
