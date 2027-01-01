# frozen_string_literal: true

module Omnizip
  module Algorithms
    # LZ4 fast compression codec.
    #
    # The LZ4 block format with the 4-byte little-endian original-size
    # prefix used by the Rust engine (`Omnizip::Implementations::Rust`).
    # LZ4 has no pure-Ruby fallback core in this gem: compression and
    # decompression are served by the Rust engine through the ffi cdylib
    # (`Backends.compress` / `Backends.decompress`). When the Rust library
    # is not available, the methods raise a clear error instead of
    # silently producing a different format.
    class LZ4 < Algorithm
      def self.metadata
        Models::AlgorithmMetadata.new.tap do |meta|
          meta.name = "lz4"
          meta.description = "LZ4 fast compression (block format)"
          meta.version = "1.0.0"
        end
      end

      def self.streaming_supported?
        true
      end

      def compress(input, output, options = {})
        data = input.read
        data = +"".b if data.nil?
        level = normalize_level(options[:level])
        compressed = Backends.compress(codec_name, data, level) do
          raise Omnizip::CompressionError,
                "LZ4 requires the Rust engine backend (pure-Ruby core is not available)"
        end
        output.write(compressed)
      end

      def decompress(input, output, _options = {})
        compressed = input.read
        return if compressed.nil? || compressed.empty?

        output.set_encoding(Encoding::BINARY)
        output.binmode
        decompressed = Backends.decompress(
          codec_name, compressed, Backends::UNKNOWN_LENGTH
        ) do
          raise Omnizip::DecompressionError,
                "LZ4 requires the Rust engine backend (pure-Ruby core is not available)"
        end
        decompressed.force_encoding(Encoding::BINARY)
        output.write(decompressed)
      end

      private

      def codec_name
        "lz4"
      end

      def normalize_level(level)
        level = 1 if level.nil?
        level.to_i.clamp(1, 1)
      end
    end

    # LZ4HC high-compression codec. Same wire format as LZ4 with a
    # hash-chain match finder and lazy parsing; levels 1..12.
    class LZ4HC < LZ4
      def self.metadata
        Models::AlgorithmMetadata.new.tap do |meta|
          meta.name = "lz4hc"
          meta.description = "LZ4 high-compression mode (hash-chain matcher)"
          meta.version = "1.0.0"
        end
      end

      private

      def codec_name
        "lz4hc"
      end

      def normalize_level(level)
        level = 9 if level.nil?
        level.to_i.clamp(1, 12)
      end
    end
  end
end

Omnizip::AlgorithmRegistry.register(:lz4, Omnizip::Algorithms::LZ4)
Omnizip::AlgorithmRegistry.register(:lz4hc, Omnizip::Algorithms::LZ4HC)
