# frozen_string_literal: true

require "pathname"

module Omnizip
  module Implementations
    module Rust
      # The loaded cdylib binding: one ffi-gem handle per Ractor,
      # lazily opened (leptris-ruby's model). The ffi gem is the ONLY
      # binding layer on every engine — Fiddle is slower and its C
      # extension is Ractor-unsafe, so it is not used. Speed on MRI
      # comes from the in-gem native extensions (`Formats::Native`,
      # `Extraction::Native`), which talk to the Rust engine through
      # the direct C ABI.
      #
      # When ffi or the cdylib cannot load, `instance` is nil and the
      # pure-Ruby core handles everything.
      class Library
        # Codecs the cdylib dispatches by name: the codec-level
        # acceleration surface (both directions by default — Rust is
        # the authority; Ruby is the fallback).
        CODECS = %w[
          bzip2 zstd lz4 lz4hc lzma xz lzma-alone lzma1 lzma2 lzip
          deflate deflate64 zlib gzip ppmd7 ppmd8
        ].freeze

        class << self
          # The binding for the current Ractor, or nil when the ffi gem
          # or the cdylib cannot load. Load failures are cached: a
          # missing library is a stable condition, not something to
          # re-attempt per call. ffi handles are Ractor-local, so the
          # cache is too.
          def instance
            Omnizip.context.memo(self, :instance) { open }
          end

          def available?
            !instance.nil?
          end

          # Which binding loaded: "ffi", or nil when none did.
          def binding_layer
            instance.nil? ? nil : "ffi"
          end

          # Whether the cdylib dispatches this codec name — exact, or
          # a param-carrying prefix ("ppmd7:o6:m16777216" under
          # "ppmd7").
          def supports?(name)
            CODECS.any? { |c| name == c || name.start_with?("#{c}:") }
          end

          # Whether the loaded cdylib can write XAR archives with the
          # store-only flag (the .pkg path). Feature-detected by the
          # `ozip_xar_writer_new` symbol, not by the version string:
          # the symbols first ship in the omnizip-rs release after
          # 0.21.117, and a development build still reports its
          # pre-release version. false when no cdylib loaded.
          def supports_xar_store?
            instance&.supports_xar_writer? || false
          end

          # Drop the cached binding so resolution reruns (test seam:
          # specs exercising fallback/absence paths need a clean
          # slate; production never calls this).
          def forget!
            Omnizip.context.delete(self, :instance)
            nil
          end

          # The Rust release the loaded cdylib was built from (e.g.
          # "0.21.112"), read through the ozip_version symbol — the
          # platform-gem smoke gate asserts it matches. nil when the
          # library is absent or predates the symbol.
          def dylib_version
            instance&.dylib_version
          end

          # Resolve the cdylib path. Precedence:
          #
          #   1. OMNIZIP_NO_RUST=1 — hard kill switch (always nil, so
          #      the pure-Ruby core handles everything; also the smoke
          #      gate for "works without Rust").
          #   2. OMNIZIP_FFI_DYLIB — explicit path (developer override).
          #   3. vendor/ — the prebuilt cdylib. Platform gems ship it
          #      here and `rake rust:build` writes here; rubygems
          #      already matched the platform at install time, so no
          #      runtime architecture probing is needed and the wrong
          #      arch cannot be picked.
          #   4. ext/ (legacy location).
          #   5. A sibling omnizip-rs checkout.
          #
          # `dirs` overrides 3-5 (spec seam: staged candidate paths).
          def resolve_path(dirs = nil)
            return nil if ENV.fetch("OMNIZIP_NO_RUST", nil) == "1"

            explicit = ENV.fetch("OMNIZIP_FFI_DYLIB", nil)
            return Pathname.new(explicit) if explicit && File.file?(explicit)

            candidates = dirs || [
              Pathname.new(__dir__).join("../../../../vendor"),
              Pathname.new(__dir__).join("../../../../ext/libomnizip_ffi"),
              *sibling_checkout,
            ]

            %w[.dylib .so .dll].each do |ext|
              candidates.each do |dir|
                path = dir.join("libomnizip_ffi#{ext}")
                return path if path.file?
              end
            end
            nil
          end

          private

          def open
            path = resolve_path
            return nil if path.nil?

            # JRuby/TruffleRuby bundle the ffi gem; MRI needs it
            # installed (it is a runtime dependency). The cdylib keeps
            # no shared state — its only global is a thread-local error
            # string — so one handle per Ractor is safe. A worker Ractor
            # on Ruby 3.3 cannot load the gem itself: preload_for_ractor!
            # requires it on the main Ractor first.
            require "ffi" unless defined?(::FFI::DynamicLibrary)
            FfiLibrary.new(path)
          rescue LoadError, StandardError => e # FFI::LoadError, ...
            warn "omnizip: rust backend unavailable (#{e.message}); using pure Ruby" if ENV["OMNIZIP_BACKEND"] == "rust"
            nil
          end

          # A sibling omnizip-rs checkout: ../omnizip-rs relative to
          # this gem's repository root.
          def sibling_checkout
            gem_root = Pathname.new(__dir__).join("../../../../..")
            %w[omnizip-rs target/release].map do |rel|
              gem_root.join(rel, "target/release")
            end
          end
        end
      end

      # Raised when a codec call fails; #message carries the Rust
      # side's last_error text. Subclasses Omnizip::Error so the
      # forced-rust tier raises the same error family as pure Ruby.
      class Error < Omnizip::Error; end
    end
  end
end
