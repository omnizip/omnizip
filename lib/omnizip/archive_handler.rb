# frozen_string_literal: true

module Omnizip
  # Unified archive handler interface for the Convenience module.
  #
  # Each format that wants to participate in Omnizip.compress_file /
  # extract_archive / etc. registers a Handler here. The Handler exposes
  # a small canonical API (+create+, +open+, +extract_to+, +list+) that
  # the Convenience module calls; the Handler then delegates to the
  # format-specific reader/writer.
  #
  # @example Register a format
  #   Omnizip::ArchiveHandler.register(:tar, TarHandler.new)
  #
  # @example Use from a caller
  #   Omnizip::ArchiveHandler.for(:tar).create(path) { |w| w.add_file(...) }
  module ArchiveHandler
    class << self
      # Register a handler for a format symbol.
      #
      # @param format [Symbol] e.g. +:zip+, +:tar+
      # @param handler [Object] responding to the Handler interface
      # @return [void]
      def register(format, handler)
        handlers[format.to_sym] = handler
      end

      # Look up the handler for +format+. Resolves a built-in constant in
      # the current Ractor when no handler has been explicitly registered.
      #
      # @param format [Symbol]
      # @return [Object]
      # @raise [Omnizip::UnsupportedFormatError] if +format+ is unknown
      def for(format)
        key = format.to_sym
        handler = handlers[key]
        return handler if handler

        handler = resolve_builtin(key)
        return handler if handler

        raise Omnizip::UnsupportedFormatError,
              "No archive handler registered for #{format.inspect}. " \
              "Registered: #{handlers.keys.join(', ')}"
      end

      # Supported format names: the built-in routes (resolved lazily by
      # +for+, so they are listed before their handler is ever loaded)
      # plus any handler registered in this Ractor's Context. Identical
      # in every Ractor.
      #
      # @return [Array<Symbol>]
      def available
        (LAZY_LOAD_CONSTANTS.keys + handlers.keys).uniq
      end

      # Remove a handler (primarily for testing).
      #
      # @return [void]
      def unregister(format)
        handlers.delete(format.to_sym)
      end

      private

      def handlers
        Omnizip.context.memo(self, :handlers) { {} }
      end

      def resolve_builtin(format)
        const_path = LAZY_LOAD_CONSTANTS[format]
        return nil unless const_path

        # Loading the handler file self-registers it; when the constant
        # was already loaded in another Ractor, instantiate it for this
        # one.
        klass = Object.const_get(const_path)
        handlers[format] ||= klass.new
      end
    end

    # Built-in handler constant paths. Plain frozen strings are shareable
    # across Ractors (unlike lambdas), so every Ractor can resolve them.
    LAZY_LOAD_CONSTANTS = {
      zip: "Omnizip::ArchiveHandlers::ZipHandler",
      rpm: "Omnizip::ArchiveHandlers::RpmHandler",
      xar: "Omnizip::ArchiveHandlers::XarHandler",
      ole: "Omnizip::ArchiveHandlers::OleHandler",
      tar: "Omnizip::ArchiveHandlers::TarHandler",
      seven_zip: "Omnizip::ArchiveHandlers::SevenZipHandler",
      rar: "Omnizip::ArchiveHandlers::RarHandler",
      cpio: "Omnizip::ArchiveHandlers::CpioHandler",
      iso: "Omnizip::ArchiveHandlers::IsoHandler",
    }.freeze
    private_constant :LAZY_LOAD_CONSTANTS
  end
end
