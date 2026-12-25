# frozen_string_literal: true

module Omnizip
  # Byte-level codec backend resolution — THE tier switch
  # (TODO.ref-parity/62). Both paths share the algorithm classes'
  # IO plumbing; only the byte core swaps.
  #
  # Policy:
  #   OMNIZIP_BACKEND=ruby   force pure Ruby everywhere
  #   OMNIZIP_BACKEND=rust   require the Rust library (raises when absent)
  #   OMNIZIP_BACKEND=auto   (default) Rust for directions marked
  #                          safe, Ruby otherwise, whenever the
  #                          cdylib is loadable
  #
  # Safety marks (owner guidance 2026-09-19: some Ruby cores are
  # LESS accurate than the Rust ports — be careful which tier is
  # trusted for what):
  #   - decompress -> :rust by default. Decode is output-invariant
  #     AND the Rust decoders carry fixes the Ruby cores lack;
  #     disagreements are treated as Ruby-side accuracy findings
  #     (see the cross-tier differential spec), not coin flips.
  #   - compress -> :ruby by default. Byte-stability for content
  #     addressing (DropId dedup assumes identical frames); the
  #     Rust encoders produce DIFFERENT valid streams (probed:
  #     bzip2 L6, Ruby 906 B vs Rust 874 B). OMNIZIP_BACKEND=rust
  #     opts into Rust encode where correctness-of-ratio is wanted
  #     over frame stability.
  module Backends
    # Codecs whose Rust encoder is BYTE-IDENTICAL to the pure-Ruby
    # 2026-09-20 policy flip (owner directive): RUST IS THE AUTHORITY
    # — its encoders/decoders are the ports validated against the
    # reference C/C++ implementations (bzip2, xz/liblzma, zstd,
    # libdeflate), and they are determinism-contracted (same input +
    # level => same bytes on every machine). :auto therefore routes
    # BOTH directions through Rust whenever the cdylib loads; encode
    # falls back to the Ruby core on any Rust error, so :auto is
    # never worse than pure Ruby. The pure-Ruby cores remain the
    # portable fallback and the OMNIZIP_BACKEND=ruby escape hatch.
    RUST_AUTHORITATIVE = true

    # usize::MAX — the FFI's "caller does not know the plaintext
    # size" sentinel (streaming decode contract).
    UNKNOWN_LENGTH = 0xFFFF_FFFF_FFFF_FFFF

    class << self
      def for(codec, _direction)
        return backend_ruby if ENV["OMNIZIP_NO_RUST"] == "1"

        mode = ENV.fetch("OMNIZIP_BACKEND", "auto")

        return backend_rust if mode == "rust"
        return backend_ruby if mode == "ruby"

        return backend_ruby unless Implementations::Rust::Library.available?
        return backend_ruby unless Implementations::Rust::Library.supports?(codec)

        backend_rust
      end

      # Compress through the tier-selected backend. The block is
      # the pure-Ruby core — evaluated ONLY on the Ruby path, so
      # the accelerated path never pays for it. A Rust encode error
      # falls back to the Ruby core (auto is never worse than pure
      # Ruby); only the forced `rust` mode propagates.
      def compress(codec, data, level, &ruby_core)
        backend = Backends.for(codec, :encode)
        return yield if backend == RubyBackend

        begin
          backend.compress(codec, data, level)
        rescue Implementations::Rust::Error => e
          raise Omnizip::CompressionError, e.message if ENV.fetch("OMNIZIP_BACKEND", "auto") == "rust"

          warn "omnizip: rust #{codec} encode failed (#{e.message}); using ruby" if ENV["OMNIZIP_BACKEND_DEBUG"]
          yield
        end
      end

      # Decompress through the tier-selected backend (output-
      # invariant: :auto prefers Rust whenever loadable). A Rust
      # failure falls back to the Ruby core — the Ruby readers are
      # the tolerant superset (legacy container variants, malformed
      # inputs they historically accept), so :auto must never be
      # WORSE than pure Ruby. Only the forced `rust` mode propagates.
      def decompress(codec, data, expected_len, &ruby_core)
        backend = Backends.for(codec, :decode)
        return yield if backend == RubyBackend

        begin
          backend.decompress(codec, data, expected_len)
        rescue Implementations::Rust::Error => e
          raise Omnizip::DecompressionError, e.message if ENV.fetch("OMNIZIP_BACKEND", "auto") == "rust"

          warn "omnizip: rust #{codec} decode failed (#{e.message}); using ruby" if ENV["OMNIZIP_BACKEND_DEBUG"]
          yield
        end
      end

      # Ruby-compatible filter (BCJ/delta) tier. `encode` true runs
      # the forward transform, false the inverse; `position` is the
      # stream offset for BCJ filters. The block is the pure-Ruby
      # reference path. Returns nil from `filter` only when the caller
      # needs to signal unavailability (not used by the block API).
      def filter(name, encode, data, position = 0, &ruby_core)
        backend = filter_library
        return yield if backend.nil?

        begin
          backend.filter_apply(name, encode, data, position)
        rescue Implementations::Rust::Error => e
          raise Omnizip::CompressionError, e.message if forced_rust?

          warn_filter_error("filter", e) if ENV["OMNIZIP_BACKEND_DEBUG"]
          yield
        end
      end

      # 7z BCJ2 standard four-stream decode.
      def bcj2_decode(streams, position: 0, expected_size: nil, &ruby_core)
        backend = filter_library
        return yield if backend.nil?

        begin
          backend.bcj2_decode(
            streams.main, streams.call, streams.jump, streams.rc,
            position, expected_size || 0
          )
        rescue Implementations::Rust::Error => e
          raise Omnizip::DecompressionError, e.message if forced_rust?

          warn_filter_error("bcj2", e) if ENV["OMNIZIP_BACKEND_DEBUG"]
          yield
        end
      end

      # Stateful XZ delta handle helpers. `xz_delta_new` returns a
      # handle when the Rust tier is available, else nil (callers keep
      # their Ruby history). Process/reset/close return nil when no
      # handle is passed.
      def xz_delta_new(distance)
        lib = filter_library
        return nil if lib.nil?

        lib.xz_delta_new(distance)
      rescue Implementations::Rust::Error => e
        raise Omnizip::CompressionError, e.message if forced_rust?

        nil
      end

      def xz_delta_process(handle, encode, data)
        lib = filter_library
        return nil if lib.nil? || handle.nil?

        lib.xz_delta_process(handle, encode, data)
      end

      def xz_delta_reset(handle)
        lib = filter_library
        return if lib.nil? || handle.nil?

        lib.xz_delta_reset(handle)
      end

      def xz_delta_close(handle)
        lib = filter_library
        return if lib.nil? || handle.nil?

        lib.xz_delta_close(handle)
      rescue Implementations::Rust::Error, StandardError
        nil
      end

      # Whether the Rust tier can decode LZMA2 streams while reporting
      # the consumed compressed length (XZ block-boundary tracking).
      def lzma2_decode_available?
        return false if ENV["OMNIZIP_NO_RUST"] == "1"

        mode = ENV.fetch("OMNIZIP_BACKEND", "auto")
        return false if mode == "ruby"

        lib = Implementations::Rust::Library.instance
        ok = !lib.nil? && lib.supports_lzma2_decode?
        return ok if ok
        return false unless mode == "rust"

        raise Omnizip::CompressionError,
              "omnizip: rust lzma2 decode backend unavailable"
      end

      # Decode a raw/standalone LZMA2 stream, returning [output,
      # consumed_bytes] or nil when the native tier is unavailable or
      # failed in auto mode (callers fall back to the Ruby core).
      def lzma2_decode(data, standalone:, dict_size:)
        lib = Implementations::Rust::Library.instance
        return nil if lib.nil? || !lib.supports_lzma2_decode?

        lib.lzma2_decode(standalone, dict_size, data)
      rescue Implementations::Rust::Error => e
        raise Omnizip::DecompressionError, e.message if forced_rust?

        warn_filter_error("lzma2", e) if ENV["OMNIZIP_BACKEND_DEBUG"]
        nil
      end

      # CRC state update (raw pre-final-XOR value). The block is the
      # Ruby per-byte fallback.
      def checksum_update(codec, state, data, &ruby_core)
        lib = checksum_library
        return yield if lib.nil?

        begin
          lib.checksum_update(codec, state, data)
        rescue Implementations::Rust::Error => e
          raise Omnizip::CompressionError, e.message if forced_rust?

          warn_filter_error(codec, e) if ENV["OMNIZIP_BACKEND_DEBUG"]
          yield
        end
      end

      # Whole-archive tier helpers: nil means "Rust unavailable or
      # entry not found — caller falls back to the Ruby reader".
      # Encrypted formats (rar, 7z) pass password:.
      def archive_entry_names(path, password: nil)
        Omnizip::Implementations::Rust::Archive.open(File.binread(path), password: password) do |a|
          return a.entry_names
        end
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing, Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # rubocop:disable-next Lint/ReturnInVoidContext
      def archive_read_entry(path, entry_name, password: nil)
        Omnizip::Implementations::Rust::Archive.open(File.binread(path), password: password) do |a|
          idx = a.entry_names.index(entry_name)
          return nil if idx.nil?

          return a.read_entry(idx)
        end
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing, Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # Per-entry metadata listing (name, sizes, checksum, times,
      # mode, kind, method, attributes). nil when the cdylib is
      # unavailable, predates the metadata accessors, or the archive
      # fails to open — the Ruby readers then list from their own
      # parse.
      def archive_entry_infos(path, password: nil)
        Omnizip::Implementations::Rust::Archive.open(File.binread(path), password: password) do |a|
          return a.entry_infos
        end
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing, Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # Whole-archive extraction tier: extracts every entry under
      # output_dir through the Rust security boundary; nil when the
      # cdylib is unavailable or the extraction fails so callers fall
      # back to their Ruby/external path.
      def archive_extract_to(path, output_dir, password: nil)
        Omnizip::Implementations::Rust::Archive.open(File.binread(path), password: password) do |a|
          a.extract_to(output_dir)
          return true
        end
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing,
             Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # MSI install-level tier: entry count and install paths, or nil
      # when the Rust MSI surface is unavailable (no cdylib, an older
      # cdylib, or any Rust error) — callers fall back to the Ruby
      # `Formats::Msi` reader.
      def msi_entry_paths(path)
        Omnizip::Implementations::Rust::Msi.open(File.binread(path)) do |m|
          return m.entry_paths
        end
      rescue Omnizip::Implementations::Rust::Msi::LibraryMissing,
             Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # MSI extraction tier: returns the number of files written, or
      # nil so the caller falls back to the Ruby reader.
      def msi_extract_to_dir(path, output_dir)
        Omnizip::Implementations::Rust::Msi.open(File.binread(path)) do |m|
          return m.extract_to_dir(output_dir, msi_path: path)
        end
      rescue Omnizip::Implementations::Rust::Msi::LibraryMissing,
             Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      # Whole-archive creation tier for XAR: returns the archive bytes
      # when the loaded cdylib carries the writer symbols, nil
      # otherwise (no cdylib, an older cdylib, or any Rust error) so
      # the handler falls back to the Ruby writer. Used only for the
      # STORE path — the default compressed path keeps the Ruby
      # writer's output stability.
      def archive_write_xar(entries, store_only: true)
        Omnizip::Implementations::Rust::Archive.write_xar(entries, store_only: store_only)
      rescue Omnizip::Implementations::Rust::Archive::LibraryMissing, Omnizip::Implementations::Rust::Error, StandardError
        nil
      end

      private

      def forced_rust?
        ENV.fetch("OMNIZIP_BACKEND", "auto") == "rust"
      end

      def filter_library
        return nil if ENV["OMNIZIP_NO_RUST"] == "1"

        mode = ENV.fetch("OMNIZIP_BACKEND", "auto")
        return nil if mode == "ruby"

        lib = Implementations::Rust::Library.instance
        return lib if lib&.supports_filters?
        return nil unless mode == "rust"

        raise Omnizip::CompressionError,
              "omnizip: rust filter backend unavailable"
      end

      def checksum_library
        return nil if ENV["OMNIZIP_NO_RUST"] == "1"

        mode = ENV.fetch("OMNIZIP_BACKEND", "auto")
        return nil if mode == "ruby"

        lib = Implementations::Rust::Library.instance
        return lib if lib&.supports_checksums?
        return nil unless mode == "rust"

        raise Omnizip::CompressionError,
              "omnizip: rust checksum backend unavailable"
      end

      def warn_filter_error(name, error)
        warn "omnizip: rust #{name} failed (#{error.message}); using ruby"
      end

      def backend_rust
        RustBackend
      end

      def backend_ruby
        RubyBackend
      end
    end

    # The pure-Ruby path: a no-op backend — callers fall back to
    # their own in-tree cores, which ARE the reference. Kept as an
    # object for symmetry with the Rust side.
    module RubyBackend
      module_function

      # :nocov:
      def compress(codec, _data, _level)
        raise Error, "#{codec}: ruby core not wired through Backends (call it directly)"
      end

      def decompress(codec, _data, _expected_len)
        raise Error, "#{codec}: ruby core not wired through Backends (call it directly)"
      end
      # :nocov:
    end

    # The Rust-accelerated path over the loaded binding: Fiddle on the
    # main Ractor, the ffi gem everywhere else (Fiddle is Ractor-unsafe).
    module RustBackend
      module_function

      def compress(codec, data, level)
        rust_library!.compress(codec, data, level)
      end

      def decompress(codec, data, expected_len)
        rust_library!.decompress(codec, data, expected_len)
      end

      def rust_library!
        lib = Implementations::Rust::Library.instance
        return lib if lib

        raise Error,
              "omnizip: rust backend unavailable " \
              "(no cdylib, or no binding could load it; install a platform " \
              "gem or use OMNIZIP_BACKEND=auto or ruby)"
      end
      private_class_method :rust_library!
    end

    class Error < StandardError; end
  end
end
