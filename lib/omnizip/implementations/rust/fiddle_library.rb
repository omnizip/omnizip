# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # The Fiddle binding of the cdylib's C ABI — the MRI fast path
      # (stdlib, zero gems). One public surface shared with
      # FfiLibrary: codec methods, whole-archive methods, error and
      # version accessors — the binding Library's facade and the
      # Archive class dispatch through.
      class FiddleLibrary
        attr_reader :handle

        # The shared function table (Fiddle::TYPE_* constants resolve
        # only after a successful require — same reason Library keeps
        # this out of the class body).
        FUNCTION_TABLE = lambda {
          {
            last_error: ["ozip_last_error", [], Fiddle::TYPE_VOIDP],
            free: ["ozip_free", %i[voidp size_t], Fiddle::TYPE_VOID],
            compress: [
              "ozip_compress",
              %i[voidp voidp size_t int voidp],
              Fiddle::TYPE_VOIDP,
            ],
            decompress: [
              "ozip_decompress",
              %i[voidp voidp size_t size_t voidp],
              Fiddle::TYPE_VOIDP,
            ],
          }
        }

        FIDDLE_ARG_TYPES = {
          pointer: ->(v) { v.nil? ? nil : Fiddle::Pointer[v] },
        }.freeze
        FIDDLE_RET_TYPES = {
          pointer: Fiddle::TYPE_VOIDP,
          void: Fiddle::TYPE_VOID,
          size_t: Fiddle::TYPE_SIZE_T,
          uint64: Fiddle::TYPE_VOIDP,
        }.freeze

        def initialize(path)
          @handle = Fiddle.dlopen(path.to_s)
          @funcs = FUNCTION_TABLE.call.each_with_object({}) do |(key, (name, args, ret)), h|
            h[key] = Fiddle::Function.new(@handle[name], args, ret)
          end
        end

        def compress(codec, data, level)
          out_len = [0].pack("Q")
          ptr = @funcs[:compress].call(codec, data, data.bytesize, level, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def decompress(codec, data, expected_len)
          out_len = [0].pack("Q")
          ptr = @funcs[:decompress].call(codec, data, data.bytesize, expected_len, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def last_error
          ptr = @funcs[:last_error].call
          ptr.null? ? "unknown error" : ptr.to_s
        end

        # Copy out + free one returned buffer: the buffer belongs to
        # the Rust allocator and must never outlive ozip_free.
        def take(ptr, len)
          s = ptr.to_s(len)
          @funcs[:free].call(ptr, len)
          s
        end

        def take_buffer(ptr, len)
          take(ptr, len)
        end

        # The Rust release this cdylib was built from, or nil when the
        # symbol is absent (dylibs older than 0.21.109).
        def dylib_version
          func = Fiddle::Function.new(@handle["ozip_version"], [], Fiddle::TYPE_VOIDP)
          ptr = func.call
          ptr.null? ? nil : ptr.to_s
        rescue StandardError
          nil
        end

        # ---- whole-archive surface (ArchHandle) ----

        def arch_open(data, password)
          pw = password&.to_s
          pw_ptr = pw && !pw.empty? ? Fiddle::Pointer[pw] : nil
          ptr = Fiddle::Function.new(
            @handle["ozip_arch_open"],
            %i[voidp size_t voidp],
            Fiddle::TYPE_VOIDP,
          ).call(Fiddle::Pointer[data], data.bytesize, pw_ptr)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def arch_count(handle)
          fn = Fiddle::Function.new(@handle["ozip_arch_count"], [:voidp], Fiddle::TYPE_SIZE_T)
          fn.call(handle)
        end

        def arch_entry_name(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_arch_entry_name"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def arch_entry_size(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_size"], %i[voidp size_t], Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        # ---- archive entry metadata (additive symbols) ----
        #
        # The probe is the capability gate: an older cdylib lacks the
        # accessors and callers fall back to the Ruby reader.

        def supports_arch_entry_metadata?
          return @supports_arch_entry_metadata if defined?(@supports_arch_entry_metadata)

          @supports_arch_entry_metadata = begin
            @handle["ozip_arch_entry_compressed_size"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def arch_entry_compressed_size(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_compressed_size"], %i[voidp size_t],
            Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def arch_entry_crc32(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_crc32"], %i[voidp size_t],
            Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def arch_entry_mtime(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_mtime"], %i[voidp size_t],
            Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def arch_entry_dos_time(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_dos_time"], %i[voidp size_t],
            Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def arch_entry_dos_date(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_dos_date"], %i[voidp size_t],
            Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def arch_entry_mode(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_mode"], %i[voidp size_t],
            Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def arch_entry_method(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_method"], %i[voidp size_t],
            Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def arch_entry_kind(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_kind"], %i[voidp size_t],
            Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def arch_entry_link_target(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_arch_entry_link_target"], %i[voidp size_t],
            Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def arch_entry_attributes(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_attributes"], %i[voidp size_t],
            Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def arch_entry_flags(handle, index)
          Fiddle::Function.new(
            @handle["ozip_arch_entry_flags"], %i[voidp size_t],
            Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def arch_read_entry(handle, index)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_arch_read_entry"], %i[voidp size_t voidp], Fiddle::TYPE_VOIDP
          ).call(handle, index, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def arch_close(handle)
          Fiddle::Function.new(@handle["ozip_arch_close"], [:voidp], Fiddle::TYPE_VOID)
            .call(handle)
        end

        # ---- MSI install-level surface (MsiHandle) ----
        #
        # Additive symbols like the XAR writer: the probe is the gate.

        def supports_msi?
          return @supports_msi if defined?(@supports_msi)

          @supports_msi = begin
            @handle["ozip_msi_open"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def msi_open(data)
          ptr = Fiddle::Function.new(
            @handle["ozip_msi_open"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(Fiddle::Pointer[data], data.bytesize)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def msi_count(handle)
          Fiddle::Function.new(@handle["ozip_msi_count"], [:voidp], Fiddle::TYPE_SIZE_T)
            .call(handle)
        end

        def msi_entry_path(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_msi_entry_path"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def msi_entry_size(handle, index)
          Fiddle::Function.new(
            @handle["ozip_msi_entry_size"], %i[voidp size_t], Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def msi_extract_to_dir(handle, output_dir, msi_path)
          rc = Fiddle::Function.new(
            @handle["ozip_msi_extract_to_dir"], %i[voidp voidp voidp], Fiddle::TYPE_LONG
          ).call(
            handle,
            Fiddle::Pointer[output_dir],
            msi_path && !msi_path.to_s.empty? ? Fiddle::Pointer[msi_path.to_s] : nil,
          )
          raise Rust::Error, last_error if rc.negative?

          rc
        end

        def msi_close(handle)
          Fiddle::Function.new(@handle["ozip_msi_close"], [:voidp], Fiddle::TYPE_VOID)
            .call(handle)
        end

        # ---- XAR writer surface (store-only .pkg support) ----
        #
        # Additive symbols: an older cdylib simply lacks them, so the
        # probe — not the version string — is the capability gate.

        def supports_xar_writer?
          return @supports_xar_writer if defined?(@supports_xar_writer)

          @supports_xar_writer = begin
            @handle["ozip_xar_writer_new"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def xar_writer_new(store_only)
          ptr = Fiddle::Function.new(
            @handle["ozip_xar_writer_new"],
            [Fiddle::TYPE_INT],
            Fiddle::TYPE_VOIDP,
          ).call(store_only ? 1 : 0)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def xar_writer_add_file(handle, name, data)
          ptr = data.empty? ? nil : Fiddle::Pointer[data]
          rc = Fiddle::Function.new(
            @handle["ozip_xar_writer_add_file"],
            %i[voidp voidp voidp size_t],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name], ptr, data.bytesize)
          raise Rust::Error, last_error unless rc.zero?
        end

        def xar_writer_add_directory(handle, name)
          rc = Fiddle::Function.new(
            @handle["ozip_xar_writer_add_directory"],
            %i[voidp voidp],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name])
          raise Rust::Error, last_error unless rc.zero?
        end

        def xar_writer_add_symlink(handle, name, target)
          rc = Fiddle::Function.new(
            @handle["ozip_xar_writer_add_symlink"],
            %i[voidp voidp voidp],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name], Fiddle::Pointer[target])
          raise Rust::Error, last_error unless rc.zero?
        end

        # Serialize and free the Rust-side writer (finish consumes it).
        def xar_writer_finish(handle)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_xar_writer_finish"],
            %i[voidp voidp],
            Fiddle::TYPE_VOIDP,
          ).call(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def xar_writer_close(handle)
          Fiddle::Function.new(
            @handle["ozip_xar_writer_close"],
            [:voidp],
            Fiddle::TYPE_VOID,
          ).call(handle)
        end

        # ---- archive extraction ----

        def arch_extract_to(handle, output_dir)
          rc = Fiddle::Function.new(
            @handle["ozip_arch_extract_to"],
            %i[voidp voidp],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[output_dir.to_s])
          raise Rust::Error, last_error if rc.negative?

          rc
        end

        # ---- PAR2 recovery surface ----
        #
        # Additive symbols: the probe is the capability gate.

        def supports_par2?
          return @supports_par2 if defined?(@supports_par2)

          @supports_par2 = begin
            @handle["ozip_par2_writer_new"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def par2_writer_new(block_size, recovery_count)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_writer_new"],
            [Fiddle::TYPE_LONG_LONG, Fiddle::TYPE_INT],
            Fiddle::TYPE_VOIDP,
          ).call(block_size, recovery_count)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_writer_add_file(handle, name, data)
          ptr = data.empty? ? nil : Fiddle::Pointer[data]
          rc = Fiddle::Function.new(
            @handle["ozip_par2_writer_add_file"],
            %i[voidp voidp voidp size_t],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name.to_s], ptr, data.bytesize)
          raise Rust::Error, last_error unless rc.zero?
        end

        def par2_writer_finish_files(handle, base_path)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_writer_finish_files"],
            %i[voidp voidp voidp],
            Fiddle::TYPE_VOIDP,
          ).call(handle, Fiddle::Pointer[base_path.to_s], out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def par2_writer_close(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_writer_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        def par2_verify_open(par2_path)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_verify_open"], [:voidp], Fiddle::TYPE_VOIDP
          ).call(Fiddle::Pointer[par2_path.to_s])
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_verify_file_count(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_file_count"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_verify_file_name(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_verify_file_name"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def par2_verify_file_size(handle, index)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_file_size"], %i[voidp size_t], Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def par2_verify_file_status(handle, index)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_file_status"], %i[voidp size_t], Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def par2_verify_file_damaged_count(handle, index)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_file_damaged_count"], %i[voidp size_t], Fiddle::TYPE_SIZE_T
          ).call(handle, index)
        end

        def par2_verify_file_hash(handle, index, which)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_verify_file_hash"], %i[voidp size_t int], Fiddle::TYPE_VOIDP
          ).call(handle, index, which)
          ptr.null? ? nil : ptr.to_s
        end

        def par2_verify_block_size(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_block_size"], [:voidp], Fiddle::TYPE_LONG_LONG
          ).call(handle)
        end

        def par2_verify_total_blocks(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_total_blocks"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_verify_recovery_blocks(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_recovery_blocks"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_verify_damaged_total(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_damaged_total"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_verify_damaged_block(handle, index)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_damaged_block"], %i[voidp size_t], Fiddle::TYPE_LONG_LONG
          ).call(handle, index)
        end

        def par2_verify_recovery_exponent(handle, index)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_recovery_exponent"], %i[voidp size_t], Fiddle::TYPE_INT
          ).call(handle, index)
        end

        def par2_verify_recovery_data(handle, index)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_verify_recovery_data"], %i[voidp size_t voidp], Fiddle::TYPE_VOIDP
          ).call(handle, index, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def par2_verify_repairable(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_repairable"], [:voidp], Fiddle::TYPE_INT
          ).call(handle)
        end

        def par2_verify_all_ok(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_all_ok"], [:voidp], Fiddle::TYPE_INT
          ).call(handle)
        end

        def par2_verify_close(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_verify_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        def par2_repair_run(par2_path, out_dir)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_repair_run"], %i[voidp voidp], Fiddle::TYPE_VOIDP
          ).call(
            Fiddle::Pointer[par2_path.to_s],
            out_dir && !out_dir.to_s.empty? ? Fiddle::Pointer[out_dir.to_s] : nil,
          )
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_repair_success(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_repair_success"], [:voidp], Fiddle::TYPE_INT
          ).call(handle)
        end

        def par2_repair_error(handle)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_repair_error"], [:voidp], Fiddle::TYPE_VOIDP
          ).call(handle)
          ptr.null? ? "" : ptr.to_s
        end

        def par2_repair_recovered_count(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_repair_recovered_count"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_repair_recovered_name(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_repair_recovered_name"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def par2_repair_recovered_blocks(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_repair_recovered_blocks"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_repair_unrecoverable_count(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_repair_unrecoverable_count"], [:voidp], Fiddle::TYPE_SIZE_T
          ).call(handle)
        end

        def par2_repair_unrecoverable_name(handle, index)
          ptr = Fiddle::Function.new(
            @handle["ozip_par2_repair_unrecoverable_name"], %i[voidp size_t], Fiddle::TYPE_VOIDP
          ).call(handle, index)
          ptr.null? ? nil : ptr.to_s
        end

        def par2_repair_close(handle)
          Fiddle::Function.new(
            @handle["ozip_par2_repair_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        # ---- RAR5 writer surface ----

        def supports_rar5_writer?
          return @supports_rar5_writer if defined?(@supports_rar5_writer)

          @supports_rar5_writer = begin
            @handle["ozip_rar5_writer_new"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def rar5_writer_new(include_mtime, include_crc32, password, kdf_count)
          pw = password&.to_s
          pw_ptr = pw && !pw.empty? ? Fiddle::Pointer[pw] : nil
          ptr = Fiddle::Function.new(
            @handle["ozip_rar5_writer_new"],
            [Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT],
            Fiddle::TYPE_VOIDP,
          ).call(include_mtime ? 1 : 0, include_crc32 ? 1 : 0, pw_ptr, kdf_count)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def rar5_writer_add_file(handle, name, data, mtime, mode)
          ptr = data.empty? ? nil : Fiddle::Pointer[data]
          rc = Fiddle::Function.new(
            @handle["ozip_rar5_writer_add_file"],
            %i[voidp voidp voidp size_t long_long int],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name.to_s], ptr, data.bytesize, mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar5_writer_add_directory(handle, name, mtime, mode)
          rc = Fiddle::Function.new(
            @handle["ozip_rar5_writer_add_directory"],
            %i[voidp voidp long_long int],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name.to_s], mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar5_writer_finish(handle)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_rar5_writer_finish"], %i[voidp voidp], Fiddle::TYPE_VOIDP
          ).call(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def rar5_writer_finish_volumes_files(handle, base_path, max_size, naming)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_rar5_writer_finish_volumes_files"],
            %i[voidp voidp long_long voidp voidp],
            Fiddle::TYPE_VOIDP,
          ).call(
            handle,
            Fiddle::Pointer[base_path.to_s],
            max_size.to_i,
            Fiddle::Pointer[naming.to_s],
            out_len,
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def rar5_writer_close(handle)
          Fiddle::Function.new(
            @handle["ozip_rar5_writer_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        # ---- RAR4 writer surface ----

        def supports_rar4_writer?
          return @supports_rar4_writer if defined?(@supports_rar4_writer)

          @supports_rar4_writer = begin
            @handle["ozip_rar4_writer_new"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def rar4_writer_new
          ptr = Fiddle::Function.new(
            @handle["ozip_rar4_writer_new"], [], Fiddle::TYPE_VOIDP
          ).call
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def rar4_writer_add_file(handle, name, data, mtime, mode)
          ptr = data.empty? ? nil : Fiddle::Pointer[data]
          rc = Fiddle::Function.new(
            @handle["ozip_rar4_writer_add_file"],
            %i[voidp voidp voidp size_t long_long int],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name.to_s], ptr, data.bytesize, mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar4_writer_add_directory(handle, name, mtime, mode)
          rc = Fiddle::Function.new(
            @handle["ozip_rar4_writer_add_directory"],
            %i[voidp voidp long_long int],
            Fiddle::TYPE_INT,
          ).call(handle, Fiddle::Pointer[name.to_s], mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar4_writer_finish(handle)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_rar4_writer_finish"], %i[voidp voidp], Fiddle::TYPE_VOIDP
          ).call(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def rar4_writer_close(handle)
          Fiddle::Function.new(
            @handle["ozip_rar4_writer_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        # ---- Ruby-compatible filter / checksum surface ----
        # Additive symbols: the probes are the capability gate for
        # older cdylibs.

        def supports_filters?
          return @supports_filters if defined?(@supports_filters)

          @supports_filters = begin
            @handle["ozip_filter"]
            @handle["ozip_bcj2_decode"]
            @handle["ozip_xz_delta_new"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def supports_checksums?
          return @supports_checksums if defined?(@supports_checksums)

          @supports_checksums = begin
            @handle["ozip_checksum_update"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def supports_lzma2_decode?
          return @supports_lzma2_decode if defined?(@supports_lzma2_decode)

          @supports_lzma2_decode = begin
            @handle["ozip_lzma2_decode"]
            true
          rescue Fiddle::DLError
            false
          end
        end

        def lzma2_decode(standalone, dict_size, data)
          consumed = [0].pack("Q")
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_lzma2_decode"],
            %i[int long_long voidp size_t voidp voidp],
            Fiddle::TYPE_VOIDP,
          ).call(
            standalone ? 1 : 0,
            dict_size.to_i,
            data.empty? ? nil : Fiddle::Pointer[data],
            data.bytesize,
            consumed,
            out_len,
          )
          raise Rust::Error, last_error if ptr.null?

          [take(ptr, out_len.unpack1("Q")), consumed.unpack1("Q")]
        end

        def filter_apply(name, encode, data, position)
          out_len = [0].pack("Q")
          input_ptr = data.empty? ? nil : Fiddle::Pointer[data]
          ptr = Fiddle::Function.new(
            @handle["ozip_filter"],
            %i[voidp int long_long voidp size_t voidp],
            Fiddle::TYPE_VOIDP,
          ).call(
            Fiddle::Pointer[name.to_s],
            encode ? 1 : 0,
            position.to_i,
            input_ptr,
            data.bytesize,
            out_len,
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def bcj2_decode(main, call_stream, jump, rc, position, expected_size)
          out_len = [0].pack("Q")
          ptr = Fiddle::Function.new(
            @handle["ozip_bcj2_decode"],
            %i[voidp size_t voidp size_t voidp size_t voidp size_t long_long size_t voidp],
            Fiddle::TYPE_VOIDP,
          ).call(
            main.empty? ? nil : Fiddle::Pointer[main], main.bytesize,
            call_stream.empty? ? nil : Fiddle::Pointer[call_stream], call_stream.bytesize,
            jump.empty? ? nil : Fiddle::Pointer[jump], jump.bytesize,
            rc.empty? ? nil : Fiddle::Pointer[rc], rc.bytesize,
            position.to_i,
            expected_size.to_i,
            out_len
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def xz_delta_new(distance)
          ptr = Fiddle::Function.new(
            @handle["ozip_xz_delta_new"], [:int], Fiddle::TYPE_VOIDP
          ).call(distance.to_i)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def xz_delta_process(handle, encode, data)
          out_len = [0].pack("Q")
          input_ptr = data.empty? ? nil : Fiddle::Pointer[data]
          ptr = Fiddle::Function.new(
            @handle["ozip_xz_delta_process"],
            %i[voidp int voidp size_t voidp],
            Fiddle::TYPE_VOIDP,
          ).call(handle, encode ? 1 : 0, input_ptr, data.bytesize, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.unpack1("Q"))
        end

        def xz_delta_reset(handle)
          Fiddle::Function.new(
            @handle["ozip_xz_delta_reset"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        def xz_delta_close(handle)
          Fiddle::Function.new(
            @handle["ozip_xz_delta_close"], [:voidp], Fiddle::TYPE_VOID
          ).call(handle)
        end

        def checksum_update(name, state, data)
          state_bytes = [state].pack("Q<")
          out_bytes = "\0" * 8
          rc = Fiddle::Function.new(
            @handle["ozip_checksum_update"],
            %i[voidp voidp voidp size_t voidp],
            Fiddle::TYPE_INT,
          ).call(
            Fiddle::Pointer[name.to_s],
            state_bytes,
            data.empty? ? nil : Fiddle::Pointer[data],
            data.bytesize,
            out_bytes,
          )
          raise Rust::Error, last_error unless rc.zero?

          out_bytes.unpack1("Q<")
        end
      end
    end
  end
end
