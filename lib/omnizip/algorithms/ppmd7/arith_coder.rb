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
      # Binary arithmetic coder behind the PPMd model: 32-bit precision,
      # probabilities on a 16-bit scale. A faithful port of the Rust
      # `codecs::arith` (omnizip-rs), so the pure-Ruby tier emits the
      # same bytes as the engine.
      PROB_SCALE = 65_536
      PRECISION = 32
      HALF = 1 << (PRECISION - 1)
      QUARTER = 1 << (PRECISION - 2)
      THREE_Q = 3 * QUARTER
      MASK = 0xFFFF_FFFF

      # Scale +count+ out of +total+ to a probability in 1...PROB_SCALE-1.
      def self.scaled_prob(count, total)
        return 1 if total.zero?

        p = ((count * PROB_SCALE) + (total / 2)) / total
        p.clamp(1, PROB_SCALE - 1)
      end

      # Encodes a bit sequence into a byte string. +prob+ passed to
      # #encode_bit is P(bit is zero), on the PROB_SCALE: the zero
      # interval is the upper part of the range.
      class ArithEncoder
        def initialize
          @low = 0
          @high = MASK
          @pending_ff = 0
          @out = String.new(encoding: Encoding::BINARY)
          @bit_buf = 0
          @bit_count = 0
        end

        def encode_bit(prob, bit)
          range = @high - @low + 1
          split = @low + range - ((range * prob) / PROB_SCALE)
          if bit
            @low = split
          else
            @high = split - 1
          end
          renormalize
        end

        # Terminate the stream and append the coded bytes to +out+
        # (returns +out+).
        def flush(out = String.new(encoding: Encoding::BINARY))
          @pending_ff += 1
          emit_bit(@low >= QUARTER)
          push_bit(false) while @bit_count != 0
          out << @out
        end

        private

        def renormalize
          loop do
            if @high < HALF
              emit_bit(false)
            elsif @low >= HALF
              emit_bit(true)
              @low -= HALF
              @high -= HALF
            elsif @low >= QUARTER && @high < THREE_Q
              @pending_ff += 1
              @low -= QUARTER
              @high -= QUARTER
            else
              break
            end
            @low <<= 1
            @high = (@high << 1) | 1
          end
        end

        def emit_bit(bit)
          push_bit(bit)
          @pending_ff.times { push_bit(!bit) }
          @pending_ff = 0
        end

        def push_bit(bit)
          @bit_buf = (@bit_buf << 1) | (bit ? 1 : 0)
          @bit_count += 1
          return unless @bit_count == 8

          @out << (@bit_buf & 0xFF).chr
          @bit_buf = 0
          @bit_count = 0
        end
      end

      # Decodes the bit sequence an ArithEncoder produced. Bits past the
      # end of the data read as zero (the encoder pads with zeros).
      class ArithDecoder
        def initialize(data)
          @low = 0
          @high = MASK
          @code = 0
          @data = data
          @pos = 0
          @bit_buf = 0
          @bit_count = 0
          PRECISION.times { @code = (@code << 1) | read_bit }
        end

        def decode_bit(prob)
          range = @high - @low + 1
          split = @low + range - ((range * prob) / PROB_SCALE)
          bit = @code > split - 1
          if bit
            @low = split
          else
            @high = split - 1
          end
          renormalize
          bit
        end

        private

        def renormalize
          loop do
            if @high < HALF
              nil
            elsif @low >= HALF
              @low -= HALF
              @high -= HALF
              @code -= HALF
            elsif @low >= QUARTER && @high < THREE_Q
              @low -= QUARTER
              @high -= QUARTER
              @code -= QUARTER
            else
              break
            end
            @low <<= 1
            @high = (@high << 1) | 1
            @code = (@code << 1) | read_bit
          end
        end

        def read_bit
          if @bit_count.zero?
            @bit_buf = @pos < @data.bytesize ? @data.getbyte(@pos).tap { @pos += 1 } : 0
            @bit_count = 8
          end
          @bit_count -= 1
          (@bit_buf >> @bit_count) & 1
        end
      end
    end
  end
end
