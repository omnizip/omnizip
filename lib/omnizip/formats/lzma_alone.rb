# frozen_string_literal: true

require "stringio"

module Omnizip
  module Formats
    #
    # LZMA_Alone (.lzma) compression format
    #
    # This is the legacy LZMA_Alone format used by LZMA Utils 4.32.x.
    # It is DIFFERENT from both XZ and LZIP formats:
    # - XZ (.xz): Container format with stream header/footer/index, LZMA2 compression
    # - LZIP (.lz): Standalone format with "LZIP" magic and CRC32 footer, LZMA1 compression
    # - LZMA_Alone (.lzma): Legacy standalone format with properties byte, LZMA1 compression
    #
    # Format structure:
    # - Properties (1 byte): encodes lc, lp, pb values
    # - Dictionary size (4 bytes, little-endian)
    # - Uncompressed size (8 bytes, little-endian, UINT64_MAX = unknown)
    # - LZMA1 compressed stream (no footer, no CRC32)
    #
    # Reference: /Users/mulgogi/src/external/xz/src/liblzma/common/alone_decoder.c
    #
    module LzmaAlone
      # Maximum valid uncompressed size (256 GiB)
      # From alone_decoder.c:118
      MAX_UNCOMPRESSED_SIZE = (1 << 38)

      # Property byte validation limits
      # From lzma_decoder.c:1218
      MAX_PROPERTY_BYTE = (((4 * 5) + 4) * 9) + 8 # = 233

      # Value indicating unknown uncompressed size
      UINT64_MAX = (1 << 64) - 1

      class << self
        # Compress a file with LZMA_Alone format
        #
        # @param input_path [String] Input file path
        # @param output_path [String] Output LZMA_Alone file path
        # @param options [Hash] Compression options
        # @option options [Integer] :lc Literal context bits (0-8, default: 3)
        # @option options [Integer] :lp Literal position bits (0-4, default: 0)
        # @option options [Integer] :pb Position bits (0-4, default: 2)
        # @option options [Integer] :dict_size Dictionary size (default: 8MB)
        # @option options [Integer] :uncompressed_size Explicit uncompressed size (default: unknown)
        def compress(input_path, output_path, options = {})
          input_data = File.binread(input_path)

          File.open(output_path, "wb") do |output|
            compress_stream(
              StringIO.new(input_data),
              output,
              options,
            )
          end
        end

        # Decompress LZMA_Alone data
        #
        # @param input [String, IO] Input data, file path, or IO object
        # @param output [String, IO, nil] Output file path or IO object
        # @param options [Hash] Options
        # @option options [Boolean] :picky If true, reject files unlikely to be .lzma (default: false)
        # @return [String, nil] Decompressed data (if output is nil)
        def decompress(input, output = nil, options = {})
          data = (Omnizip::IO::Source.for(input).read || "").b

          result = Backends.decompress(
            "lzma-alone", data, Backends::UNKNOWN_LENGTH
          ) do
            decoder = Omnizip::Algorithms::LZMA::LzmaAloneDecoder.new(
              StringIO.new(data),
              options,
            )
            decoder.decode_stream
          end

          if output
            Omnizip::IO::Sink.for(output).write(result)
          else
            result
          end
        end

        # Decode LZMA_Alone data (alias for decompress with no output)
        #
        # @param input [String, IO] Input LZMA_Alone data or file path
        # @return [String] Decompressed data
        def decode(input)
          decompress(input)
        end

        # Compress data stream with LZMA_Alone format
        #
        # @param input_io [IO] Input stream
        # @param output_io [IO] Output stream
        # @param options [Hash] Compression options
        def compress_stream(input_io, output_io, options = {})
          input_data = (input_io.read || "").b

          # Get encoding parameters
          lc = options[:lc] || 3
          lp = options[:lp] || 0
          pb = options[:pb] || 2
          dict_size = options[:dict_size] || (8 * 1024 * 1024)
          uncompressed_size = options[:uncompressed_size] || input_data.bytesize

          codec = "lzma-alone:lc=#{lc},lp=#{lp},pb=#{pb}," \
                  "dict=#{dict_size},size=#{uncompressed_size}"
          output_io.write(
            Backends.compress(codec, input_data, 5) do
              # Encode properties byte
              prop_byte = (((pb * 5) + lp) * 9) + lc

              body = Algorithms::LZMA::Lzma1Encoder
                .new(dict_size: dict_size, lc: lc, lp: lp, pb: pb)
                .encode(input_data)

              [
                prop_byte, dict_size, uncompressed_size
              ].pack("CVQ<") + body
            end,
          )
        end

        # Decompress LZMA_Alone stream
        #
        # @param input_io [IO] Input stream
        # @param output_io [IO] Output stream
        # @param options [Hash] Options
        # @return [Hash] Metadata (lc, lp, pb, dict_size, uncompressed_size)
        def decompress_stream(input_io, output_io, options = {})
          output_io.set_encoding(Encoding::BINARY)
          input_data = (input_io.read || "").b
          fallback_meta = nil

          result = Backends.decompress(
            "lzma-alone", input_data, Backends::UNKNOWN_LENGTH
          ) do
            decoder = Omnizip::Algorithms::LZMA::LzmaAloneDecoder.new(
              StringIO.new(input_data), options
            )
            data = decoder.decode_stream
            fallback_meta = {
              lc: decoder.lc,
              lp: decoder.lp,
              pb: decoder.pb,
              dict_size: decoder.dict_size,
              uncompressed_size: decoder.uncompressed_size,
            }
            data
          end

          output_io.write(result)
          fallback_meta || header_metadata(input_data)
        end

        private

        # Parse the 13-byte .lzma header into the metadata hash
        # returned by decompress_stream (native decode path).
        def header_metadata(data)
          prop = data.getbyte(0) || 0
          lc = prop % 9
          remainder = prop / 9
          lp = remainder % 5
          pb = remainder / 5
          {
            lc: lc,
            lp: lp,
            pb: pb,
            dict_size: data.byteslice(1, 4).unpack1("V"),
            uncompressed_size: data.byteslice(5, 8).unpack1("Q<"),
          }
        end
      end
    end
  end
end
