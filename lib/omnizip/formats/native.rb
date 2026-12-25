# frozen_string_literal: true

module Omnizip
  module Formats
    # The Rust engine tier: the gem's own native extension
    # (ext/microsoft_native, built by rb-sys at install — or precompiled
    # in the platform gems). When present, the CAB read path routes
    # through Omnizip::Formats::Native::Cabinet at native speed; when absent
    # (non-CRuby engines, OMNIZIP_MICROSOFT_PURE_RUBY=1, or a skipped build),
    # everything falls back to the pure-Ruby reader transparently.
    #
    # The extension marks itself Ractor-safe at init, so worker Ractors use
    # it too (each Ractor builds its own objects; the engine keeps no
    # shared state).
    #
    # The magnus extension defines the Omnizip::Formats::Native module itself —
    # this file only REOPENS it for the availability probe, so load
    # order never matters.
    module Native
      class << self
        # Whether the Rust engine is loaded and usable. Probed once per
        # Ractor.
        # OMNIZIP_MICROSOFT_PURE_RUBY=1 forces the pure-Ruby reader at runtime,
        # exactly as the build-time gate skips the extension.
        def available?
          return false if ENV["OMNIZIP_MICROSOFT_PURE_RUBY"] == "1"

          Omnizip.context.memo(self, :available) do
            # Loaded already — by preload_for_ractor! or an earlier probe
            # in this Ractor. A worker Ractor on Ruby 3.3 cannot require.
            next true if loaded?

            require_native
            loaded?
          rescue LoadError, StandardError
            # No binary for this ABI, a skipped build, or an un-preloaded
            # Ruby 3.3 worker: the pure-Ruby reader takes over.
            false
          end
        end

        private

        def loaded?
          !defined?(Omnizip::Formats::Native::Cabinet).nil?
        end

        # Cross-built platform gems stage one binary per Ruby ABI
        # (lib/omnizip/formats/<major.minor>/microsoft_native.so);
        # source installs compile a single binary directly under
        # lib/omnizip/formats/.
        def require_native
          abi = RUBY_VERSION.split(".")[0, 2].join(".")
          require "omnizip/formats/#{abi}/microsoft_native"
        rescue LoadError
          require "omnizip/formats/microsoft_native"
        end
      end
    end
  end
end
