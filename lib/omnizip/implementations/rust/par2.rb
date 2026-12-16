# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # PAR2 recovery-set acceleration over the cdylib: standard PAR
      # 2.0 create / verify / repair (interoperable with par2cmdline).
      # Binding-agnostic through Library.instance (Fiddle or ffi).
      class Par2
        class LibraryMissing < StandardError; end

        class << self
          def available?
            lib = Library.instance
            !lib.nil? && lib.supports_par2?
          rescue StandardError
            false
          end

          def create_files(base_path, files, block_size:, recovery_count:)
            lib = library
            handle = lib.par2_writer_new(block_size.to_i, recovery_count.to_i)
            finishing = false
            begin
              files.each do |name, data|
                lib.par2_writer_add_file(handle, name, data)
              end
              finishing = true
              raw = lib.par2_writer_finish_files(handle, base_path.to_s)
            rescue StandardError
              lib.par2_writer_close(handle) unless finishing
              raise
            end
            raw.split("\0")
          end

          def verify(par2_path)
            lib = library
            handle = lib.par2_verify_open(par2_path.to_s)
            begin
              files = Array.new(lib.par2_verify_file_count(handle)) do |i|
                {
                  name: lib.par2_verify_file_name(handle, i),
                  size: lib.par2_verify_file_size(handle, i),
                  status: status_name(lib.par2_verify_file_status(handle, i)),
                  damaged_count: lib.par2_verify_file_damaged_count(handle, i),
                  file_id: lib.par2_verify_file_hash(handle, i, 0),
                  hash_full: lib.par2_verify_file_hash(handle, i, 1),
                  hash_16k: lib.par2_verify_file_hash(handle, i, 2),
                }
              end
              damaged_blocks = Array.new(lib.par2_verify_damaged_total(handle)) do |i|
                lib.par2_verify_damaged_block(handle, i)
              end
              recovery = Array.new(lib.par2_verify_recovery_blocks(handle)) do |i|
                {
                  exponent: lib.par2_verify_recovery_exponent(handle, i),
                  data: lib.par2_verify_recovery_data(handle, i),
                }
              end
              {
                files: files,
                damaged_blocks: damaged_blocks,
                recovery: recovery,
                block_size: lib.par2_verify_block_size(handle),
                total_blocks: lib.par2_verify_total_blocks(handle),
                recovery_blocks: lib.par2_verify_recovery_blocks(handle),
                repairable: lib.par2_verify_repairable(handle) != 0,
                all_ok: lib.par2_verify_all_ok(handle) != 0,
              }
            ensure
              lib.par2_verify_close(handle)
            end
          end

          def repair(par2_path, output_dir: nil)
            lib = library
            handle = lib.par2_repair_run(par2_path.to_s, output_dir)
            begin
              success = lib.par2_repair_success(handle) != 0
              recovered = Array.new(lib.par2_repair_recovered_count(handle)) do |i|
                lib.par2_repair_recovered_name(handle, i)
              end
              unrecoverable = Array.new(lib.par2_repair_unrecoverable_count(handle)) do |i|
                lib.par2_repair_unrecoverable_name(handle, i)
              end
              {
                success: success,
                recovered_files: recovered,
                recovered_blocks: lib.par2_repair_recovered_blocks(handle),
                unrecoverable: unrecoverable,
                error_message: success ? nil : lib.par2_repair_error(handle),
              }
            ensure
              lib.par2_repair_close(handle)
            end
          end

          private

          def library
            lib = Library.instance
            raise LibraryMissing, "omnizip-ffi cdylib not loaded" unless lib
            unless lib.supports_par2?
              raise LibraryMissing, "cdylib has no PAR2 surface (ozip_par2_writer_new missing)"
            end

            lib
          end

          def status_name(code)
            case code
            when 0 then :ok
            when 1 then :missing
            else :damaged
            end
          end
        end
      end
    end
  end
end
