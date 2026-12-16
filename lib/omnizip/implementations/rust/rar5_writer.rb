# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # RAR5 archive writer acceleration over the cdylib: standard
      # RAR5 STORE archives with optional AES-256-CBC file encryption
      # and single-pass or multi-volume output.
      class Rar5Writer
        class LibraryMissing < StandardError; end

        def self.available?
          lib = Library.instance
          !lib.nil? && lib.supports_rar5_writer?
        rescue StandardError
          false
        end

        def initialize(include_mtime:, include_crc32:, password: nil, kdf_count: 18)
          @lib = Library.instance
          raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless @lib
          unless @lib.supports_rar5_writer?
            raise LibraryMissing,
                  "cdylib has no RAR5 writer surface (ozip_rar5_writer_new missing)"
          end

          @consumed = false
          @handle = @lib.rar5_writer_new(
            include_mtime, include_crc32, password, kdf_count
          )
        end

        def add_file(name, data, mtime:, mode: 0o644)
          @lib.rar5_writer_add_file(@handle, name, data, mtime, mode)
        end

        def add_directory(name, mtime:, mode: 0o755)
          @lib.rar5_writer_add_directory(@handle, name, mtime, mode)
        end

        def finish_to_bytes
          @consumed = true
          @lib.rar5_writer_finish(@handle)
        end

        def finish_to_volumes(base_path, max_volume_size, naming)
          @consumed = true
          raw = @lib.rar5_writer_finish_volumes_files(
            @handle, base_path, max_volume_size, naming
          )
          raw.split("\0")
        end

        def close
          return if @consumed

          @consumed = true
          @lib.rar5_writer_close(@handle)
        end
      end
    end
  end
end
