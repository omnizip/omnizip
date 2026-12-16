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

        def initialize(data, password: nil)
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
      end
    end
  end
end
