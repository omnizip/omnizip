# frozen_string_literal: true

module Omnizip
  module Extraction
    # The Rust engine tier: the gem's own native extension
    # (ext/extraction_native, built by rb-sys at install — or precompiled
    # in the platform gems). When present, the extraction registry routes
    # the engine's types through Omnizip::Extraction::Native (native speed); every
    # other type — and every flow without it, on non-CRuby engines, or
    # with OMNIZIP_EXTRACTION_PURE_RUBY=1 — falls back to the pure-Ruby extractors.
    #
    # The extension marks itself Ractor-safe at init, so worker Ractors use
    # it too (every call works on caller-owned buffers; the engine keeps no
    # shared state).
    #
    # The magnus extension defines the Omnizip::Extraction::Native module itself —
    # this file only REOPENS it for the availability probe, so load
    # order never matters.
    module Native
      class << self
        # Whether the Rust engine is loaded and usable. Probed once per
        # Ractor.
        # OMNIZIP_EXTRACTION_PURE_RUBY=1 forces the pure-Ruby extractors at
        # runtime, exactly as the build-time gate skips the extension.
        def available?
          return false if ENV["OMNIZIP_EXTRACTION_PURE_RUBY"] == "1"

          Omnizip.context.memo(self, :available) { probe }
        end

        # Whether the loaded engine exposes the recursive walker. Older
        # native binaries predate `extract_recursive`; those keep using
        # the per-archive Ruby recursion.
        def recursive_available?
          available? && !defined?(Omnizip::Extraction::Native.extract_recursive).nil?
        end

        # Whether the loaded engine exposes the streaming extraction API
        # (engine 0.21.169 `extract_to_dir_with_options`).
        def stream_extract_available?
          available? && !defined?(Omnizip::Extraction::Native.stream_extract_to_dir).nil?
        end

        # Bounded-memory streaming extraction of an archive file to a
        # directory (engine `extract_to_dir_with_options`). Returns the
        # engine stats hash (format, entries, files, directories,
        # symlinks, hard_links, skipped, bytes_written).
        #
        # Each limit keyword is optional: +nil+ disables that guard,
        # a positive integer caps it, and -1 keeps the engine's default
        # policy limit. +buffer_size+ is the fixed entry copy buffer
        # (nil keeps the engine default, 64 KiB).
        def extract_to_dir(archive_path, output_dir, buffer_size: nil,
                           max_total_size: nil, max_entry_size: nil,
                           max_entry_count: nil, max_ratio: nil)
          unless stream_extract_available?
            raise LoadError, "streaming extraction is unavailable"
          end

          Omnizip::Extraction::Native.stream_extract_to_dir(
            archive_path.to_s, output_dir.to_s,
            buffer_size.to_i,
            max_total_size.to_i, max_entry_size.to_i,
            max_entry_count.to_i, max_ratio.to_i,
          )
        end

        private

        def probe
          # Loaded already — by preload_for_ractor! or an earlier probe in
          # this Ractor. A worker Ractor on Ruby 3.3 cannot require.
          return true if loaded?

          require_native
          loaded?
        rescue LoadError, StandardError
          # No binary for this ABI, a skipped build, or an un-preloaded
          # Ruby 3.3 worker: the pure-Ruby extractors take over.
          false
        end

        def loaded?
          !defined?(Omnizip::Extraction::Native.extract).nil?
        end

        # Cross-built platform gems stage one binary per Ruby ABI
        # (lib/omnizip/extraction/<major.minor>/extraction_native.so); source
        # installs compile a single binary directly under
        # lib/omnizip/extraction/.
        def require_native
          abi = RUBY_VERSION.split(".")[0, 2].join(".")
          require "omnizip/extraction/#{abi}/extraction_native"
        rescue LoadError
          require "omnizip/extraction/extraction_native"
        end
      end
    end
  end
end
