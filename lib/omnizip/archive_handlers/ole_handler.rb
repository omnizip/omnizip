# frozen_string: true

require "fileutils"

module Omnizip
  module ArchiveHandlers
    # Read-only adapter for OLE compound documents ( MSI installers,
    # legacy Office binaries): stream listing, reading, and
    # extraction. Stream names are listed exactly as stored — MSI
    # installers mangle their table-stream names in a
    # MSI-domain encoding this handler does not decode.
    #
    # Model note: list/read_entry deliberately stay pure-Ruby — the
    # engine's OLE reader flattens the storage tree, so its names are
    # not the user-visible top-level model this handler serves (pinned
    # in rust_tier_handlers_spec). Extraction rides the engine tier:
    # it writes the same tree to disk, and no name crosses the API.
    class OleHandler
      def create(_path, **_options)
        raise Omnizip::UnsupportedFormatError,
              "compound documents cannot be created through the " \
              "convenience API; use Omnizip::Formats::Ole directly"
      end

      def extract_to(path, output_dir, **_)
        tier_extract(path, output_dir) || ruby_extract(path, output_dir)
      end

      def list(path, details: false, **_)
        entries = Omnizip::Formats::Ole.list(path)
        return entries unless details

        entries.map { |name| { name: name, size: nil, directory: false } }
      end

      def read_entry(path, entry_name, **_)
        Omnizip::Formats::Ole.read(path, entry_name)
      end

      private

      # One cdylib pass for the whole tree; nil on any Rust failure
      # (or a name that cannot be safely placed) so the Ruby reader
      # takes over.
      def tier_extract(path, output_dir)
        Omnizip::Implementations::Rust::Archive.open(File.binread(path)) do |archive|
          names = archive.entry_names
          targets = names.map { |name| safe_join(output_dir, name) }
          return nil if targets.any?(&:nil?)

          dirs = directory_entries(names)
          written = []
          names.each_with_index do |_name, index|
            target = targets[index]
            if dirs[index]
              FileUtils.mkdir_p(target)
            else
              FileUtils.mkdir_p(File.dirname(target))
              File.binwrite(target, archive.read_entry(index))
              written << target
            end
          end
          written
        end
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing,
             Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # The archive tier lists storage (directory) entries as plain
      # names with empty payloads — no trailing slash, so a storage
      # cannot be told from an empty stream by its own entry alone. A
      # name is a directory when it is an ancestor of another entry (or
      # already ends in a slash); writing it as a file would collide
      # with the children's mkdir_p (omnizip#166).
      def directory_entries(names)
        parents = {}
        names.each do |name|
          prefix = nil
          name.split("/")[0...-1].each do |part|
            prefix = prefix ? "#{prefix}/#{part}" : part
            parents[prefix] = true
          end
        end
        names.map { |name| name.end_with?("/") || parents.key?(name) }
      end

      def ruby_extract(path, output_dir)
        Omnizip::Formats::Ole.extract(path, output_dir)
        Dir.glob(File.join(output_dir, "**", "*"))
          .select { |f| File.file?(f) }
      end

      # OLE stream paths are storage/stream components; refuse
      # traversal so a hostile document cannot escape output_dir.
      def safe_join(base, rel)
        out = base
        any = false
        rel.split("/").each do |part|
          return nil if part.empty? || part == "." || part == ".." || part.include?("\\")

          out = File.join(out, part)
          any = true
        end
        any ? out : nil
      end
    end
  end
end

Omnizip::ArchiveHandler.register(:ole, Omnizip::ArchiveHandlers::OleHandler.new)
