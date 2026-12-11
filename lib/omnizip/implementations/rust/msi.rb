# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # MSI install-level acceleration over the cdylib: the File-table
      # entries resolved to install paths, and whole-package extraction
      # from the Media cabinets — the tier surface behind the Ruby
      # `Formats::Msi` reader. Raises LibraryMissing when no cdylib is
      # loaded or it predates the `ozip_msi_*` symbols, so callers fall
      # back. Binding-agnostic: dispatches through whichever backend
      # loaded.
      class Msi
        class LibraryMissing < StandardError; end

        def self.open(data)
          msi = new(data)
          yield msi
        ensure
          msi&.close
        end

        def initialize(data)
          lib = Library.instance
          raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless lib
          raise LibraryMissing, "omnizip-ffi cdylib predates the MSI surface" unless lib.supports_msi?

          @lib = lib
          @handle = @lib.msi_open(data)
        end

        def entry_count
          @lib.msi_count(@handle)
        end

        # Install paths (`SourceDir/PFiles/...`), one per File-table row.
        def entry_paths
          (0...entry_count).map do |i|
            @lib.msi_entry_path(@handle, i)
          end
        end

        def entry_size(index)
          @lib.msi_entry_size(@handle, index)
        end

        # Extract every file from the Media cabinets into `output_dir`
        # (external cabinets resolve next to `msi_path`). Returns the
        # number of files written.
        def extract_to_dir(output_dir, msi_path: nil)
          @lib.msi_extract_to_dir(@handle, output_dir, msi_path)
        end

        def close
          return unless @handle

          @lib.msi_close(@handle)
          @handle = nil
        end
      end
    end
  end
end
