# frozen_string_literal: true

module Omnizip
  module Implementations
    module Rust
      # The ffi-gem binding of the cdylib's C ABI — the JRuby /
      # TruffleRuby acceleration path (leptris-ruby's model: those
      # engines ship no Fiddle) and the binding every non-main Ractor
      # uses (Fiddle's C extension is Ractor-unsafe). Mirrors
      # FiddleLibrary's public surface exactly, so the Library facade
      # and the Archive class are binding-agnostic.
      class FfiLibrary
        attr_reader :mod

        # One function module per loaded image, like one Fiddle::Handle.
        # Built without the FFI::Library DSL: ffi_lib and attach_function
        # keep their handles in module instance variables, which Ruby
        # 3.4/4.0 do not let a non-main Ractor set. Closures over the
        # Ractor-local DynamicLibrary hand out the same module surface.
        def self.attach(path)
          library = ::FFI::DynamicLibrary.open(path.to_s, ::FFI::DynamicLibrary::RTLD_LAZY)
          mod = Module.new
          mod.define_singleton_method(:attach_function) do |name, args, ret|
            address = library.find_function(name.to_s)
            raise ::FFI::NotFoundError.new(name.to_s, [path.to_s]) unless address

            fn = ::FFI::Function.new(ret, args, address)
            define_singleton_method(name) { |*values| fn.call(*values) }
          end
          mod.attach_function :ozip_compress,
                              %i[string buffer_in size_t int pointer], :pointer
          mod.attach_function :ozip_decompress,
                              %i[string buffer_in size_t size_t pointer], :pointer
          mod.attach_function :ozip_last_error, [], :pointer
          mod.attach_function :ozip_free, %i[pointer size_t], :void
          mod.attach_function :ozip_version, [], :pointer
          mod.attach_function :ozip_arch_open,
                              %i[buffer_in size_t string], :pointer
          mod.attach_function :ozip_arch_count, [:pointer], :size_t
          mod.attach_function :ozip_arch_entry_name,
                              %i[pointer size_t], :pointer
          mod.attach_function :ozip_arch_entry_size,
                              %i[pointer size_t], :uint64
          mod.attach_function :ozip_arch_read_entry,
                              %i[pointer size_t pointer], :pointer
          mod.attach_function :ozip_arch_close, [:pointer], :void
          # Additive MSI install-level symbols: attached when present
          # (same pattern as the XAR writer), #supports_msi? answers
          # false when the loaded cdylib predates them.
          begin
            mod.attach_function :ozip_msi_open, %i[buffer_in size_t], :pointer
            mod.attach_function :ozip_msi_count, [:pointer], :size_t
            mod.attach_function :ozip_msi_entry_path, %i[pointer size_t], :pointer
            mod.attach_function :ozip_msi_entry_size, %i[pointer size_t], :uint64
            mod.attach_function :ozip_msi_extract_to_dir, %i[pointer string string], :long
            mod.attach_function :ozip_msi_close, [:pointer], :void
          rescue FFI::NotFoundError
            nil
          end
          # Additive XAR-writer symbols (store-only .pkg support): an
          # older cdylib lacks them, and attach_function raises
          # FFI::NotFoundError — swallowed here so the library still
          # loads and #supports_xar_writer? answers false.
          begin
            mod.attach_function :ozip_xar_writer_new, [:int], :pointer
            mod.attach_function :ozip_xar_writer_add_file,
                                %i[pointer string buffer_in size_t], :int
            mod.attach_function :ozip_xar_writer_add_directory,
                                %i[pointer string], :int
            mod.attach_function :ozip_xar_writer_add_symlink,
                                %i[pointer string string], :int
            mod.attach_function :ozip_xar_writer_finish,
                                %i[pointer pointer], :pointer
            mod.attach_function :ozip_xar_writer_close, [:pointer], :void
          rescue ::FFI::NotFoundError
            nil
          end
          # Additive extraction + PAR2 symbols: absent on older cdylibs.
          begin
            mod.attach_function :ozip_arch_extract_to,
                                %i[pointer string], :int
          rescue ::FFI::NotFoundError
            nil
          end
          # Additive archive entry metadata accessors: absent on older
          # cdylibs (#supports_arch_entry_metadata? answers false).
          begin
            mod.attach_function :ozip_arch_entry_compressed_size,
                                %i[pointer size_t], :uint64
            mod.attach_function :ozip_arch_entry_crc32,
                                %i[pointer size_t], :int64
            mod.attach_function :ozip_arch_entry_mtime,
                                %i[pointer size_t], :int64
            mod.attach_function :ozip_arch_entry_dos_time,
                                %i[pointer size_t], :int
            mod.attach_function :ozip_arch_entry_dos_date,
                                %i[pointer size_t], :int
            mod.attach_function :ozip_arch_entry_mode,
                                %i[pointer size_t], :int64
            mod.attach_function :ozip_arch_entry_method,
                                %i[pointer size_t], :int
            mod.attach_function :ozip_arch_entry_kind,
                                %i[pointer size_t], :int
            mod.attach_function :ozip_arch_entry_link_target,
                                %i[pointer size_t], :pointer
            mod.attach_function :ozip_arch_entry_attributes,
                                %i[pointer size_t], :int64
            mod.attach_function :ozip_arch_entry_flags,
                                %i[pointer size_t], :int
          rescue ::FFI::NotFoundError
            nil
          end
          begin
            mod.attach_function :ozip_rar4_writer_new, [], :pointer
            mod.attach_function :ozip_rar4_writer_add_file,
                                %i[pointer string buffer_in size_t uint64 uint32], :int
            mod.attach_function :ozip_rar4_writer_add_directory,
                                %i[pointer string uint64 uint32], :int
            mod.attach_function :ozip_rar4_writer_finish,
                                %i[pointer pointer], :pointer
            mod.attach_function :ozip_rar4_writer_close, [:pointer], :void
          rescue ::FFI::NotFoundError
            nil
          end
          begin
            mod.attach_function :ozip_rar5_writer_new,
                                %i[uint32 uint32 string uint32], :pointer
            mod.attach_function :ozip_rar5_writer_add_file,
                                %i[pointer string buffer_in size_t uint64 uint32], :int
            mod.attach_function :ozip_rar5_writer_add_directory,
                                %i[pointer string uint64 uint32], :int
            mod.attach_function :ozip_rar5_writer_finish,
                                %i[pointer pointer], :pointer
            mod.attach_function :ozip_rar5_writer_finish_volumes_files,
                                %i[pointer string uint64 string pointer], :pointer
            mod.attach_function :ozip_rar5_writer_close, [:pointer], :void
          rescue ::FFI::NotFoundError
            nil
          end
          begin
            mod.attach_function :ozip_par2_writer_new, %i[uint64 uint32], :pointer
            mod.attach_function :ozip_par2_writer_add_file,
                                %i[pointer string buffer_in size_t], :int
            mod.attach_function :ozip_par2_writer_finish_files,
                                %i[pointer string pointer], :pointer
            mod.attach_function :ozip_par2_writer_close, [:pointer], :void
            mod.attach_function :ozip_par2_verify_open, %i[string], :pointer
            mod.attach_function :ozip_par2_verify_file_count, [:pointer], :size_t
            mod.attach_function :ozip_par2_verify_file_name,
                                %i[pointer size_t], :pointer
            mod.attach_function :ozip_par2_verify_file_size,
                                %i[pointer size_t], :uint64
            mod.attach_function :ozip_par2_verify_file_status,
                                %i[pointer size_t], :int
            mod.attach_function :ozip_par2_verify_file_damaged_count,
                                %i[pointer size_t], :size_t
            mod.attach_function :ozip_par2_verify_file_hash,
                                %i[pointer size_t int], :pointer
            mod.attach_function :ozip_par2_verify_block_size, [:pointer], :uint64
            mod.attach_function :ozip_par2_verify_total_blocks, [:pointer], :size_t
            mod.attach_function :ozip_par2_verify_recovery_blocks, [:pointer], :size_t
            mod.attach_function :ozip_par2_verify_damaged_total, [:pointer], :size_t
            mod.attach_function :ozip_par2_verify_damaged_block,
                                %i[pointer size_t], :uint64
            mod.attach_function :ozip_par2_verify_recovery_exponent,
                                %i[pointer size_t], :uint32
            mod.attach_function :ozip_par2_verify_recovery_data,
                                %i[pointer size_t pointer], :pointer
            mod.attach_function :ozip_par2_verify_repairable, [:pointer], :int
            mod.attach_function :ozip_par2_verify_all_ok, [:pointer], :int
            mod.attach_function :ozip_par2_verify_close, [:pointer], :void
            mod.attach_function :ozip_par2_repair_run,
                                %i[string string], :pointer
            mod.attach_function :ozip_par2_repair_success, [:pointer], :int
            mod.attach_function :ozip_par2_repair_error, [:pointer], :pointer
            mod.attach_function :ozip_par2_repair_recovered_count,
                                [:pointer], :size_t
            mod.attach_function :ozip_par2_repair_recovered_name,
                                %i[pointer size_t], :pointer
            mod.attach_function :ozip_par2_repair_recovered_blocks,
                                [:pointer], :size_t
            mod.attach_function :ozip_par2_repair_unrecoverable_count,
                                [:pointer], :size_t
            mod.attach_function :ozip_par2_repair_unrecoverable_name,
                                %i[pointer size_t], :pointer
            mod.attach_function :ozip_par2_repair_close, [:pointer], :void
          rescue ::FFI::NotFoundError
            nil
          end
          # Additive filter/checksum symbols (older cdylibs lack them).
          begin
            mod.attach_function :ozip_filter,
                                %i[string int int64 buffer_in size_t pointer], :pointer
            mod.attach_function :ozip_bcj2_decode,
                                %i[buffer_in size_t buffer_in size_t buffer_in size_t
                                   buffer_in size_t int64 size_t pointer], :pointer
            mod.attach_function :ozip_xz_delta_new, [:uint32], :pointer
            mod.attach_function :ozip_xz_delta_process,
                                %i[pointer int buffer_in size_t pointer], :pointer
            mod.attach_function :ozip_xz_delta_reset, [:pointer], :void
            mod.attach_function :ozip_xz_delta_close, [:pointer], :void
            mod.attach_function :ozip_checksum_update,
                                %i[string buffer_in buffer_in size_t pointer], :int
            mod.attach_function :ozip_lzma2_decode,
                                %i[int uint64 buffer_in size_t pointer pointer], :pointer
          rescue ::FFI::NotFoundError
            nil
          end
          mod
        end

        def initialize(path)
          @mod = self.class.attach(path)
        end

        def compress(codec, data, level)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_compress(codec, data, data.bytesize, level, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def decompress(codec, data, expected_len)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_decompress(codec, data, data.bytesize,
                                    expected_len, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def last_error
          ptr = mod.ozip_last_error
          ptr.null? ? "unknown error" : ptr.read_string
        end

        # Copy out + free one returned buffer: the buffer belongs to
        # the Rust allocator and must never outlive ozip_free.
        def take(ptr, len)
          s = ptr.read_string(len)
          mod.ozip_free(ptr, len)
          s
        end

        def take_buffer(ptr, len)
          take(ptr, len)
        end

        # The Rust release this cdylib was built from, or nil when the
        # symbol is absent (dylibs older than 0.21.109).
        def dylib_version
          ptr = mod.ozip_version
          ptr.null? ? nil : ptr.read_string
        rescue ::FFI::NotFoundError
          nil
        end

        # ---- whole-archive surface (ArchHandle) ----
        # FFI auto-converts a Ruby String for a :pointer argument and
        # nil to NULL, and the handle travels as a naked pointer.

        def arch_open(data, password)
          ptr = mod.ozip_arch_open(data, data.bytesize, password)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def arch_count(handle)
          mod.ozip_arch_count(handle)
        end

        def arch_entry_name(handle, index)
          ptr = mod.ozip_arch_entry_name(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def arch_entry_size(handle, index)
          mod.ozip_arch_entry_size(handle, index)
        end

        # ---- archive entry metadata (additive symbols) ----

        def supports_arch_entry_metadata?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_arch_entry_compressed_size)
        end

        def arch_entry_compressed_size(handle, index)
          mod.ozip_arch_entry_compressed_size(handle, index)
        end

        def arch_entry_crc32(handle, index)
          mod.ozip_arch_entry_crc32(handle, index)
        end

        def arch_entry_mtime(handle, index)
          mod.ozip_arch_entry_mtime(handle, index)
        end

        def arch_entry_dos_time(handle, index)
          mod.ozip_arch_entry_dos_time(handle, index)
        end

        def arch_entry_dos_date(handle, index)
          mod.ozip_arch_entry_dos_date(handle, index)
        end

        def arch_entry_mode(handle, index)
          mod.ozip_arch_entry_mode(handle, index)
        end

        def arch_entry_method(handle, index)
          mod.ozip_arch_entry_method(handle, index)
        end

        def arch_entry_kind(handle, index)
          mod.ozip_arch_entry_kind(handle, index)
        end

        def arch_entry_link_target(handle, index)
          ptr = mod.ozip_arch_entry_link_target(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def arch_entry_attributes(handle, index)
          mod.ozip_arch_entry_attributes(handle, index)
        end

        def arch_entry_flags(handle, index)
          mod.ozip_arch_entry_flags(handle, index)
        end

        def arch_read_entry(handle, index)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_arch_read_entry(handle, index, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def supports_msi?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_msi_open)
        end

        def msi_open(data)
          ptr = mod.ozip_msi_open(data, data.bytesize)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def msi_count(handle)
          mod.ozip_msi_count(handle)
        end

        def msi_entry_path(handle, index)
          ptr = mod.ozip_msi_entry_path(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def msi_entry_size(handle, index)
          mod.ozip_msi_entry_size(handle, index)
        end

        def msi_extract_to_dir(handle, output_dir, msi_path)
          rc = mod.ozip_msi_extract_to_dir(
            handle, output_dir, msi_path && !msi_path.to_s.empty? ? msi_path.to_s : nil
          )
          raise Rust::Error, last_error if rc.negative?

          rc
        end

        def msi_close(handle)
          mod.ozip_msi_close(handle)
        end

        def arch_close(handle)
          mod.ozip_arch_close(handle)
        end

        # ---- XAR writer surface (store-only .pkg support) ----
        #
        # The symbols are attached conditionally above, so an older
        # cdylib answers false and callers fall back to the Ruby
        # writer — never to a silently compressed archive.
        def supports_xar_writer?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_xar_writer_new)
        end

        def xar_writer_new(store_only)
          ptr = mod.ozip_xar_writer_new(store_only ? 1 : 0)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def xar_writer_add_file(handle, name, data)
          rc = mod.ozip_xar_writer_add_file(handle, name, data, data.bytesize)
          raise Rust::Error, last_error unless rc.zero?
        end

        def xar_writer_add_directory(handle, name)
          rc = mod.ozip_xar_writer_add_directory(handle, name)
          raise Rust::Error, last_error unless rc.zero?
        end

        def xar_writer_add_symlink(handle, name, target)
          rc = mod.ozip_xar_writer_add_symlink(handle, name, target)
          raise Rust::Error, last_error unless rc.zero?
        end

        # Serialize and free the Rust-side writer (finish consumes it).
        def xar_writer_finish(handle)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_xar_writer_finish(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def xar_writer_close(handle)
          mod.ozip_xar_writer_close(handle)
        end

        # ---- archive extraction ----

        def arch_extract_to(handle, output_dir)
          rc = mod.ozip_arch_extract_to(handle, output_dir.to_s)
          raise Rust::Error, last_error if rc.negative?

          rc
        end

        # ---- PAR2 recovery surface ----

        def supports_par2?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_par2_writer_new)
        end

        def par2_writer_new(block_size, recovery_count)
          ptr = mod.ozip_par2_writer_new(block_size, recovery_count)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_writer_add_file(handle, name, data)
          rc = mod.ozip_par2_writer_add_file(handle, name.to_s, data, data.bytesize)
          raise Rust::Error, last_error unless rc.zero?
        end

        def par2_writer_finish_files(handle, base_path)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_par2_writer_finish_files(handle, base_path.to_s, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def par2_writer_close(handle)
          mod.ozip_par2_writer_close(handle)
        end

        def par2_verify_open(par2_path)
          ptr = mod.ozip_par2_verify_open(par2_path.to_s)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_verify_file_count(handle)
          mod.ozip_par2_verify_file_count(handle)
        end

        def par2_verify_file_name(handle, index)
          ptr = mod.ozip_par2_verify_file_name(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def par2_verify_file_size(handle, index)
          mod.ozip_par2_verify_file_size(handle, index)
        end

        def par2_verify_file_status(handle, index)
          mod.ozip_par2_verify_file_status(handle, index)
        end

        def par2_verify_file_damaged_count(handle, index)
          mod.ozip_par2_verify_file_damaged_count(handle, index)
        end

        def par2_verify_file_hash(handle, index, which)
          ptr = mod.ozip_par2_verify_file_hash(handle, index, which)
          ptr.null? ? nil : ptr.read_string
        end

        def par2_verify_block_size(handle)
          mod.ozip_par2_verify_block_size(handle)
        end

        def par2_verify_total_blocks(handle)
          mod.ozip_par2_verify_total_blocks(handle)
        end

        def par2_verify_recovery_blocks(handle)
          mod.ozip_par2_verify_recovery_blocks(handle)
        end

        def par2_verify_damaged_total(handle)
          mod.ozip_par2_verify_damaged_total(handle)
        end

        def par2_verify_damaged_block(handle, index)
          mod.ozip_par2_verify_damaged_block(handle, index)
        end

        def par2_verify_recovery_exponent(handle, index)
          mod.ozip_par2_verify_recovery_exponent(handle, index)
        end

        def par2_verify_recovery_data(handle, index)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_par2_verify_recovery_data(handle, index, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def par2_verify_repairable(handle)
          mod.ozip_par2_verify_repairable(handle)
        end

        def par2_verify_all_ok(handle)
          mod.ozip_par2_verify_all_ok(handle)
        end

        def par2_verify_close(handle)
          mod.ozip_par2_verify_close(handle)
        end

        def par2_repair_run(par2_path, out_dir)
          ptr = mod.ozip_par2_repair_run(par2_path.to_s, out_dir)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def par2_repair_success(handle)
          mod.ozip_par2_repair_success(handle)
        end

        def par2_repair_error(handle)
          ptr = mod.ozip_par2_repair_error(handle)
          ptr.null? ? "" : ptr.read_string
        end

        def par2_repair_recovered_count(handle)
          mod.ozip_par2_repair_recovered_count(handle)
        end

        def par2_repair_recovered_name(handle, index)
          ptr = mod.ozip_par2_repair_recovered_name(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def par2_repair_recovered_blocks(handle)
          mod.ozip_par2_repair_recovered_blocks(handle)
        end

        def par2_repair_unrecoverable_count(handle)
          mod.ozip_par2_repair_unrecoverable_count(handle)
        end

        def par2_repair_unrecoverable_name(handle, index)
          ptr = mod.ozip_par2_repair_unrecoverable_name(handle, index)
          ptr.null? ? nil : ptr.read_string
        end

        def par2_repair_close(handle)
          mod.ozip_par2_repair_close(handle)
        end

        # ---- RAR5 writer surface ----

        def supports_rar5_writer?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_rar5_writer_new)
        end

        def rar5_writer_new(include_mtime, include_crc32, password, kdf_count)
          pw = password&.to_s
          pw = nil if pw && pw.empty?
          ptr = mod.ozip_rar5_writer_new(
            include_mtime ? 1 : 0, include_crc32 ? 1 : 0, pw, kdf_count
          )
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def rar5_writer_add_file(handle, name, data, mtime, mode)
          rc = mod.ozip_rar5_writer_add_file(
            handle, name.to_s, data, data.bytesize, mtime.to_i, mode
          )
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar5_writer_add_directory(handle, name, mtime, mode)
          rc = mod.ozip_rar5_writer_add_directory(handle, name.to_s, mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar5_writer_finish(handle)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_rar5_writer_finish(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def rar5_writer_finish_volumes_files(handle, base_path, max_size, naming)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_rar5_writer_finish_volumes_files(
            handle, base_path.to_s, max_size.to_i, naming.to_s, out_len
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def rar5_writer_close(handle)
          mod.ozip_rar5_writer_close(handle)
        end

        # ---- RAR4 writer surface ----

        def supports_rar4_writer?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_rar4_writer_new)
        end

        def rar4_writer_new
          ptr = mod.ozip_rar4_writer_new
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def rar4_writer_add_file(handle, name, data, mtime, mode)
          rc = mod.ozip_rar4_writer_add_file(
            handle, name.to_s, data, data.bytesize, mtime.to_i, mode
          )
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar4_writer_add_directory(handle, name, mtime, mode)
          rc = mod.ozip_rar4_writer_add_directory(handle, name.to_s, mtime.to_i, mode)
          raise Rust::Error, last_error unless rc.zero?
        end

        def rar4_writer_finish(handle)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_rar4_writer_finish(handle, out_len)
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def rar4_writer_close(handle)
          mod.ozip_rar4_writer_close(handle)
        end

        # ---- Ruby-compatible filter / checksum surface ----

        def supports_filters?
          # allowed: feature detection on optional cdylib symbols.
          mod.respond_to?(:ozip_filter) &&
            # allowed: feature detection on optional cdylib symbols.
            mod.respond_to?(:ozip_bcj2_decode) &&
            # allowed: feature detection on optional cdylib symbols.
            mod.respond_to?(:ozip_xz_delta_new)
        end

        def supports_checksums?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_checksum_update)
        end

        def filter_apply(name, encode, data, position)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_filter(
            name.to_s, encode ? 1 : 0, position.to_i,
            data, data.bytesize, out_len
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def bcj2_decode(main, call_stream, jump, rc, position, expected_size)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_bcj2_decode(
            main, main.bytesize,
            call_stream, call_stream.bytesize,
            jump, jump.bytesize,
            rc, rc.bytesize,
            position.to_i, expected_size.to_i, out_len
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def xz_delta_new(distance)
          ptr = mod.ozip_xz_delta_new(distance.to_i)
          raise Rust::Error, last_error if ptr.null?

          ptr
        end

        def xz_delta_process(handle, encode, data)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_xz_delta_process(
            handle, encode ? 1 : 0, data, data.bytesize, out_len
          )
          raise Rust::Error, last_error if ptr.null?

          take(ptr, out_len.read_ulong)
        end

        def xz_delta_reset(handle)
          mod.ozip_xz_delta_reset(handle)
        end

        def xz_delta_close(handle)
          mod.ozip_xz_delta_close(handle)
        end

        def supports_lzma2_decode?
          # allowed: feature detection on an optional cdylib symbol.
          mod.respond_to?(:ozip_lzma2_decode)
        end

        def lzma2_decode(standalone, dict_size, data)
          consumed = ::FFI::MemoryPointer.new(:size_t)
          out_len = ::FFI::MemoryPointer.new(:size_t)
          ptr = mod.ozip_lzma2_decode(
            standalone ? 1 : 0, dict_size.to_i, data, data.bytesize,
            consumed, out_len
          )
          raise Rust::Error, last_error if ptr.null?

          [take(ptr, out_len.read_ulong), consumed.read_ulong]
        end

        def checksum_update(name, state, data)
          state_bytes = [state].pack("Q<")
          out_buf = ::FFI::MemoryPointer.new(:uint8, 8)
          rc = mod.ozip_checksum_update(
            name.to_s, state_bytes, data, data.bytesize, out_buf
          )
          raise Rust::Error, last_error unless rc.zero?

          out_buf.get_uint64(0)
        end
      end
    end
  end
end
