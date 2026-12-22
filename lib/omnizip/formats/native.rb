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
    # The magnus extension defines the Omnizip::Formats::Native module itself —
    # this file only REOPENS it for the availability probe, so load
    # order never matters.
    module Native
      class << self
        # Whether the Rust engine is loaded and usable. Probed once.
        # OMNIZIP_MICROSOFT_PURE_RUBY=1 forces the pure-Ruby reader at runtime,
        # exactly as the build-time gate skips the extension.
        def available?
          return false if ENV["OMNIZIP_MICROSOFT_PURE_RUBY"] == "1"
          return false unless Omnizip::RactorState.main?

          Omnizip::RactorState.memo(self, :available) do
            # Cross-built platform gems stage one binary per Ruby ABI
            # (lib/microsoft/<major>.<minor>/microsoft_native.so);
            # source installs compile a single binary directly under
            # lib/microsoft/.
            begin
              abi = RUBY_VERSION.split(".")[0, 2].join(".")
              require "omnizip/formats/#{abi}/microsoft_native"
            rescue LoadError
              require "omnizip/formats/microsoft_native"
            end
            defined?(Omnizip::Formats::Native::Cabinet) ? true : false
          rescue LoadError
            false
          end
        end
      end
    end
  end
end
