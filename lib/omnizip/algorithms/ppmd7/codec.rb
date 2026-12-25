# frozen_string_literal: true

# Copyright (C) 2025 Ribose Inc.
#
# Permission is hereby granted, free of charge, to any person obtaining a
# copy of this software and associated documentation files (the "Software"),
# to deal in the Software without restriction, including without limitation
# the rights to use, copy, modify, merge, publish, distribute, sublicense,
# and/or sell copies of the Software, and to permit persons to whom the
# Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included
# in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
# THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
# FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.

module Omnizip
  module Algorithms
    class PPMd7 < Algorithm
      # Whole-buffer PPMd7: the container the Rust engine uses, so a
      # stream from either tier decodes with the other.
      #
      #   "PPMD\0"  max_order (1 byte)  uncompressed size (u32 LE)  bitstream
      module Codec
        HEADER_SIZE = 10

        module_function

        # Compress +data+ (order +max_order+, arena budget +mem_size+
        # bytes) into a container.
        def compress(data, max_order = Constants::DEFAULT_ORDER, mem_size = Constants::DEFAULT_MEM_SIZE)
          validate_order!(max_order)
          data = data.b
          out = String.new(encoding: Encoding::BINARY)
          out << Constants::MAGIC
          out << max_order.chr
          out << [data.bytesize].pack("V")
          return out if data.empty?

          model = Model.new(max_order, mem_size, data.bytesize)
          enc = ArithEncoder.new
          data.each_byte { |byte| model.encode_byte(enc, byte) }
          enc.flush(out)
          out
        end

        # Decompress a container. +expected_len+ (when given) must match
        # the size the header carries.
        def decompress(bytes, expected_len = nil, mem_size = Constants::DEFAULT_MEM_SIZE)
          bytes = bytes.b
          if bytes.bytesize < HEADER_SIZE
            raise Omnizip::DecompressionError, "PPMd7 container too short"
          end
          if bytes.byteslice(0, 5) != Constants::MAGIC
            raise Omnizip::DecompressionError, "not a PPMd7 stream (bad magic)"
          end

          max_order = bytes.getbyte(5)
          size = bytes.byteslice(6, 4).unpack1("V")
          if expected_len && expected_len != size
            raise Omnizip::DecompressionError,
                  "PPMd7 size mismatch: header says #{size}, caller expects #{expected_len}"
          end

          validate_order!(max_order)
          out = String.new(encoding: Encoding::BINARY)
          return out if size.zero?

          model = Model.new(max_order, mem_size, size)
          dec = ArithDecoder.new(bytes.byteslice(HEADER_SIZE, bytes.bytesize - HEADER_SIZE))
          size.times { out << model.decode_byte(dec) }
          out
        end

        # Order a compression level maps to (the engine's mapping).
        def level_to_order(level)
          if level <= 2
            2
          elsif level <= 6
            4
          elsif level <= 12
            6
          else
            8
          end
        end

        def validate_order!(max_order)
          return if max_order.between?(Constants::MIN_ORDER, Constants::MAX_ORDER)

          raise Omnizip::CompressionError,
                "PPMd7 order #{max_order} outside #{Constants::MIN_ORDER}..#{Constants::MAX_ORDER}"
        end
      end
    end
  end
end
