# frozen_string_literal: true

require "stringio"

module Omnizip
  module Formats
    module Zip
      # ZIP method 14 (LZMA) payload codec.
      #
      # PKWARE APPNOTE method 14 payload layout:
      #   2 bytes LZMA version info (26.0)
      #   2 bytes properties size (5)
      #   5 bytes LZMA properties (prop byte + dict size LE u32)
      #   raw LZMA1 stream (EOS marker; general-purpose flag bit 1)
      module LzmaCodec
        VERSION_INFO = [0x1a, 0x00].pack("CC").freeze
        PROPS_SIZE = 5
        LC = 3
        LP = 0
        PB = 2
        DICT_SIZE = 8 * 1024 * 1024
        PROP_BYTE = (((PB * 5) + LP) * 9) + LC

        module_function

        def encode(data, level: 6)
          body = Backends.compress(
            "lzma1:lc=#{LC},lp=#{LP},pb=#{PB},dict=#{DICT_SIZE},eopm=1",
            data, level.to_i
          ) do
            Algorithms::LZMA::Lzma1Encoder
              .new(dict_size: DICT_SIZE, lc: LC, lp: LP, pb: PB)
              .encode(data)
          end
          (VERSION_INFO + [PROPS_SIZE, PROP_BYTE].pack("vC") +
            [DICT_SIZE].pack("V") + body).b
        end

        def decode(data, uncompressed_size:, fallback:)
          raw = data.b
          return fallback.call if raw.bytesize < 9

          props_len = raw.byteslice(2, 2).unpack1("v")
          body_start = 4 + props_len
          if props_len >= PROPS_SIZE && body_start <= raw.bytesize
            props = raw.byteslice(4, PROPS_SIZE)
            body = raw.byteslice(body_start, raw.bytesize - body_start)
            full = props + [uncompressed_size].pack("Q<") + body
            return Omnizip::Formats::LzmaAlone.decompress(StringIO.new(full))
          end

          fallback.call
        end
      end
    end
  end
end
