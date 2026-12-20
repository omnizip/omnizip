# frozen_string_literal: true

module Cabriolet
  # The Rust engine tier: the gem's own native extension
  # (ext/cabriolet_native, built by rb-sys at install — or precompiled
  # in the platform gems). When present, the CAB read path routes
  # through Cabriolet::Native::Cabinet at native speed; when absent
  # (non-CRuby engines, CABRIOLET_PURE_RUBY=1, or a skipped build),
  # everything falls back to the pure-Ruby reader transparently.
  #
  # The magnus extension defines the Cabriolet::Native module itself —
  # this file only REOPENS it for the availability probe, so load
  # order never matters.
  module Native
    class << self
      # Whether the Rust engine is loaded and usable. Probed once.
      # CABRIOLET_PURE_RUBY=1 forces the pure-Ruby reader at runtime,
      # exactly as the build-time gate skips the extension.
      def available?
        return false if ENV["CABRIOLET_PURE_RUBY"] == "1"
        return @available unless @available.nil?

        @available = begin
          # Cross-built platform gems stage one binary per Ruby ABI
          # (lib/cabriolet/<major>.<minor>/cabriolet_native.so);
          # source installs compile a single binary directly under
          # lib/cabriolet/.
          begin
            abi = RUBY_VERSION.split(".")[0, 2].join(".")
            require "cabriolet/#{abi}/cabriolet_native"
          rescue LoadError
            require "cabriolet/cabriolet_native"
          end
          defined?(Cabriolet::Native::Cabinet) ? true : false
        rescue LoadError
          false
        end
      end
    end
  end
end
