# frozen_string_literal: true

module Omnizip
  module Extraction
    # The Rust engine tier: the gem's own native extension
    # (ext/nested_native, built by rb-sys at install — or precompiled
    # in the platform gems). When present, the extraction registry routes
    # the engine's types through Omnizip::Extraction::Native (native speed); every
    # other type — and every flow without it, on non-CRuby engines, or
    # with OMNIZIP_NESTED_PURE_RUBY=1 — falls back to the pure-Ruby extractors.
    #
    # The magnus extension defines the Omnizip::Extraction::Native module itself —
    # this file only REOPENS it for the availability probe, so load
    # order never matters.
    module Native
      class << self
        # Whether the Rust engine is loaded and usable. Probed once.
        # OMNIZIP_NESTED_PURE_RUBY=1 forces the pure-Ruby extractors at
        # runtime, exactly as the build-time gate skips the extension.
        def available?
          return false if ENV["OMNIZIP_NESTED_PURE_RUBY"] == "1"
          return false unless Omnizip::RactorState.main?

          Omnizip::RactorState.memo(self, :available) { probe }
        end

        # Whether the loaded engine exposes the recursive walker. Older
        # native binaries predate `extract_recursive`; those keep using
        # the per-archive Ruby recursion.
        def recursive_available?
          available? && !defined?(Omnizip::Extraction::Native.extract_recursive).nil?
        end

        private

        def probe
          require_native
          defined?(Omnizip::Extraction::Native.extract) ? true : false
        rescue LoadError
          false
        end

        def require_native
          # Cross-built platform gems stage one binary per Ruby ABI
          # (lib/nested/<major>.<minor>/nested_native.so); source
          # installs compile a single binary directly under lib/nested/.
          abi = RUBY_VERSION.split(".")[0, 2].join(".")
          require "omnizip/extraction/#{abi}/nested_native"
        rescue LoadError
          require "omnizip/extraction/nested_native"
        end
      end
    end
  end
end
