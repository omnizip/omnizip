# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # Whole-archive acceleration over the cdylib: open any supported
      # format (auto-detected), list entries, read entry bytes. This is
      # the archive-level tier surface — the Ruby core remains the
      # fallback (the cdylib unavailable ⇒ these raise LibraryMissing
      # and callers fall back). Binding-agnostic: dispatches through
      # whichever backend loaded (Fiddle on MRI, ffi on
      # JRuby/TruffleRuby).
      class Archive
        class LibraryMissing < StandardError; end

        KIND_NAMES = {
          0 => :regular,
          1 => :directory,
          2 => :symlink,
          3 => :hard_link,
          4 => :other,
        }.freeze
        private_constant :KIND_NAMES

        # Whether the archive tier is enabled for the current process
        # (OMNIZIP_NO_RUST=1 and OMNIZIP_BACKEND=ruby keep every
        # archive operation pure Ruby).
        def self.enabled?
          return false if ENV["OMNIZIP_NO_RUST"] == "1"

          ENV.fetch("OMNIZIP_BACKEND", "auto") != "ruby"
        end

        def initialize(data, password: nil)
          raise LibraryMissing, "Rust archive tier disabled" unless self.class.enabled?

          lib = Library.instance
          raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless lib

          @lib = lib
          @handle = @lib.arch_open(data, password)
        end

        def entry_count
          @lib.arch_count(@handle)
        end

        def entry_names
          (0...entry_count).map do |i|
            @lib.arch_entry_name(@handle, i)
          end
        end

        def entry_size(index)
          @lib.arch_entry_size(@handle, index)
        end

        # Per-entry metadata records from the archive tier (the same
        # fields the Ruby readers expose for listing). Raises
        # LibraryMissing when the loaded cdylib predates the metadata
        # accessors so callers fall back to the Ruby reader.
        def entry_infos
          unless @lib.supports_arch_entry_metadata?
            raise LibraryMissing,
                  "cdylib has no archive entry metadata accessors"
          end

          (0...entry_count).map { |index| entry_info(index) }
        end

        # Read one entry's uncompressed bytes.
        #
        # @return [String] binary
        def read_entry(index)
          @lib.arch_read_entry(@handle, index)
        end

        def close
          return unless @handle

          @lib.arch_close(@handle)
          @handle = nil
        end

        # Extract every entry under output_dir through the Rust
        # security boundary (path traversal / symlink / budget guards).
        def extract_to(output_dir)
          @lib.arch_extract_to(@handle, output_dir)
        end

        def self.open(data, password: nil)
          archive = new(data, password: password)
          yield archive
        ensure
          archive&.close
        end

        # One entry staged for {.write_xar}: regular file (+data+),
        # directory, or symlink (+target+).
        XarEntry = Struct.new(:name, :kind, :data, :target, keyword_init: true)

        # Serialize a store-only XAR through the cdylib writer handle.
        # Raises LibraryMissing when no cdylib is loaded or it predates
        # the writer symbols, so callers fall back to the pure-Ruby
        # writer instead of silently producing a compressed archive.
        #
        # @param entries [Array<XarEntry>]
        # @param store_only [Boolean] XAR entries stored (octet-stream)
        # @return [String] archive bytes
        def self.write_xar(entries, store_only: true)
          raise LibraryMissing, "Rust archive tier disabled" unless enabled?

          lib = Library.instance
          raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless lib

          unless lib.supports_xar_writer?
            raise LibraryMissing,
                  "cdylib has no XAR writer (ozip_xar_writer_new missing)"
          end

          handle = lib.xar_writer_new(store_only)
          begin
            entries.each do |entry|
              case entry.kind
              when :file
                lib.xar_writer_add_file(handle, entry.name, entry.data || "")
              when :directory
                lib.xar_writer_add_directory(handle, entry.name)
              when :symlink
                lib.xar_writer_add_symlink(handle, entry.name, entry.target)
              else
                raise Error, "unknown XAR entry kind #{entry.kind.inspect}"
              end
            end
          rescue StandardError
            # Abort before finish so the Rust-side writer is freed.
            lib.xar_writer_close(handle)
            raise
          end
          # finish consumes (and frees) the Rust-side handle.
          lib.xar_writer_finish(handle)
        end

        private

        def entry_info(index)
          flags = @lib.arch_entry_flags(@handle, index)
          {
            name: utf8(@lib.arch_entry_name(@handle, index)),
            size: @lib.arch_entry_size(@handle, index),
            compressed_size: @lib.arch_entry_compressed_size(@handle, index),
            crc32: optional(@lib.arch_entry_crc32(@handle, index)),
            mtime: optional(@lib.arch_entry_mtime(@handle, index)),
            dos_time: optional(@lib.arch_entry_dos_time(@handle, index)),
            dos_date: optional(@lib.arch_entry_dos_date(@handle, index)),
            mode: optional(@lib.arch_entry_mode(@handle, index)),
            method: optional(@lib.arch_entry_method(@handle, index)),
            kind: KIND_NAMES.fetch(@lib.arch_entry_kind(@handle, index), :other),
            link_target: utf8(@lib.arch_entry_link_target(@handle, index)),
            attributes: optional(@lib.arch_entry_attributes(@handle, index)),
            has_stream: flags.negative? ? nil : flags.anybits?(1),
            is_empty: flags.negative? ? nil : flags.anybits?(2),
            is_anti: flags.negative? ? nil : flags.anybits?(4),
          }
        end

        def optional(value)
          value.negative? ? nil : value
        end

        # The FFI layer hands back ASCII-8BIT strings; Rust strings are
        # UTF-8 (lossily decoded), matching the Ruby readers' names.
        def utf8(value)
          value&.dup&.force_encoding(Encoding::UTF_8)
        end
      end
    end
  end
end
