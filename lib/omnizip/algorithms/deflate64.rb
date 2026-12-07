# frozen_string_literal: true

module Omnizip
  module Algorithms
    # Deflate64 (Enhanced Deflate) compression algorithm.
    #
    # Implements the PKWARE Deflate64 wire format used by ZIP
    # compression method 9: RFC 1951 block structure (BFINAL/BTYPE,
    # stored/fixed/dynamic blocks, HCLEN code-length coding) with a
    # 64 KiB sliding window (32-entry distance alphabet) and length
    # code 285 carrying 16 extra bits (lengths 3..65_538).
    #
    # The stream is raw Deflate64 — no zlib wrapper — which is what
    # ZIP method 9 entries carry. The pure-Ruby core here is the
    # portable fallback for the Rust tier (+Backends+).
    class Deflate64 < Algorithm
      # Nested classes - autoloaded
      autoload :Constants, "omnizip/algorithms/deflate64/constants"
      autoload :Decoder, "omnizip/algorithms/deflate64/decoder"
      autoload :Encoder, "omnizip/algorithms/deflate64/encoder"
      autoload :HuffmanCoder, "omnizip/algorithms/deflate64/huffman_coder"
      autoload :LZ77Encoder, "omnizip/algorithms/deflate64/lz77_encoder"

      # Constants
      DICTIONARY_SIZE = 65_536 # 64KB window

      # Algorithm metadata
      def self.metadata
        Models::AlgorithmMetadata.new.tap do |meta|
          meta.name = "deflate64"
          meta.description = "Enhanced Deflate with 64KB window"
          meta.version = "1.0.0"
        end
      end

      # Compress input stream to output stream
      #
      # @param input [IO] Input stream
      # @param output [IO] Output stream
      # @param options [Hash] Compression options
      # @option options [Integer] :level Compression level (0-9)
      def compress(input, output, options = {})
        data = input.read
        data = +"".b if data.nil?
        level = normalize_level(options[:level])

        # The Rust tier speaks the same wire format ("deflate64");
        # the Ruby block is the pure-Ruby fallback.
        compressed = Backends.compress("deflate64", data, level) do
          Encoder.encode(data, level: level)
        end
        output.write(compressed)
      end

      # Decompress input stream to output stream
      #
      # @param input [IO] Input stream of raw Deflate64 wire bytes
      # @param output [IO] Output stream
      # @param options [Hash] Decompression options
      def decompress(input, output, _options = {})
        compressed = input.read
        return if compressed.nil? || compressed.empty?

        # Set output to binary mode if it's a StringIO
        output.set_encoding(Encoding::BINARY)
        output.binmode

        decompressed = Backends.decompress(
          "deflate64", compressed, Backends::UNKNOWN_LENGTH
        ) do
          Decoder.decode(compressed)
        end

        # Force binary encoding to match original data
        decompressed.force_encoding(Encoding::BINARY)

        output.write(decompressed)
      end

      # Check if streaming is supported
      #
      # @return [Boolean] Always true for Deflate64
      def self.streaming_supported?
        true
      end

      # Get dictionary size
      #
      # @return [Integer] 64KB
      def self.dictionary_size
        DICTIONARY_SIZE
      end

      # Get compression method ID for ZIP format
      #
      # @return [Integer] Method 9
      def self.compression_method
        9
      end

      private

      def normalize_level(level)
        level = 6 if level.nil?
        level = 6 if level.negative?
        level.clamp(0, 9)
      end
    end
  end
end

# Register algorithm
Omnizip::AlgorithmRegistry.register(:deflate64, Omnizip::Algorithms::Deflate64)
