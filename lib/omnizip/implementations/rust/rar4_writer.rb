# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # RAR4 STORE archive writer over the cdylib.
      class Rar4Writer
        class LibraryMissing < StandardError; end

        def self.available?
          lib = Library.instance
          !lib.nil? && lib.supports_rar4_writer?
        rescue StandardError
          false
        end

        def initialize
          @lib = Library.instance
          raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless @lib
          unless @lib.supports_rar4_writer?
            raise LibraryMissing,
                  "cdylib has no RAR4 writer surface (ozip_rar4_writer_new missing)"
          end

          @consumed = false
          @handle = @lib.rar4_writer_new
        end

        def add_file(name, data, mtime:, mode: 0o644)
          @lib.rar4_writer_add_file(@handle, name, data, mtime, mode)
        end

        def add_directory(name, mtime:, mode: 0o755)
          @lib.rar4_writer_add_directory(@handle, name, mtime, mode)
        end

        def finish_to_bytes
          @consumed = true
          @lib.rar4_writer_finish(@handle)
        end

        def close
          return if @consumed

          @consumed = true
          @lib.rar4_writer_close(@handle)
        end
      end
    end
  end
end
