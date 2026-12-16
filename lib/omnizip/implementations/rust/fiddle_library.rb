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
      end
    end
  end
end
