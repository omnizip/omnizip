# frozen_string_literal: true

require "stringio"

module Omnizip
  module Algorithms
    class Deflate64
      # Wire-format Deflate64 decoder.
      #
      # Parses RFC 1951 block structure (stored / fixed / dynamic)
      # with the Deflate64 extensions: a 32-entry distance alphabet
      # covering a 64 KiB window and length code 285 with 16 extra
      # bits (lengths 3..65_538). Invalid streams fail closed with
      # Omnizip::DecompressionError.
      class Decoder
        include Constants

        FIXED_LITERAL_LENGTHS = (0...FIXED_LITERAL_CODES).map do |symbol|
          case symbol
          when 0..143 then 8
          when 144..255 then 9
          when 256..279 then 7
          else 8
          end
        end.freeze

        FIXED_DISTANCE_LENGTHS = Array.new(DISTANCE_CODES, 5).freeze

        # Decode a raw Deflate64 stream.
        #
        # @param data [String] raw wire bytes
        # @return [String] plaintext
        def self.decode(data)
          new(StringIO.new(data.to_s.b)).decode
        end

        attr_reader :window_size

        def initialize(input_stream)
          @input_stream = input_stream
          @window_size = DICTIONARY_SIZE
        end

        # Decompress the configured input stream to +output_stream+.
        #
        # @param output_stream [IO] plaintext destination
        # @return [void]
        def decompress(output_stream)
          output_stream.write(decode)
        end

        # Decode the configured input stream.
        #
        # @return [String] plaintext
        def decode
          data = @input_stream.read
          return +"".b if data.nil? || data.empty?

          @data = data.b
          @reader = BitReader.new(@data)
          @output = +"".b
          read_blocks
          @output
        end

        private

        def read_blocks
          loop do
            if @reader.eof?
              raise Omnizip::DecompressionError,
                    "truncated Deflate64 stream: no final block"
            end
            final = @reader.bit
            read_block(@reader.bits(2))
            break if final == 1
          end
        end

        def read_block(type)
          case type
          when BLOCK_TYPE_STORED
            read_stored_block
          when BLOCK_TYPE_FIXED
            read_compressed_block(FIXED_LITERAL_LENGTHS,
                                  FIXED_DISTANCE_LENGTHS)
          when BLOCK_TYPE_DYNAMIC
            read_compressed_block(*read_dynamic_tables)
          else
            raise Omnizip::DecompressionError,
                  "invalid Deflate64 block type 3 (reserved)"
          end
        end

        def read_stored_block
          @reader.align
          position, length = stored_block_position
          @output << @data.byteslice(position, length)
          @reader.seek_byte(position + length)
        end

        def stored_block_position
          position = @reader.byte_position
          if position + 4 > @data.bytesize
            raise Omnizip::DecompressionError,
                  "truncated Deflate64 stored block header"
          end
          length, nlength = @data.byteslice(position, 4).unpack("vv")
          unless nlength == (0xFFFF ^ length)
            raise Omnizip::DecompressionError,
                  "Deflate64 stored block LEN/NLEN mismatch"
          end
          if position + 4 + length > @data.bytesize
            raise Omnizip::DecompressionError,
                  "truncated Deflate64 stored block"
          end
          [position + 4, length]
        end

        def read_dynamic_tables
          hlit = @reader.bits(5) + 257
          hdist = @reader.bits(5) + 1
          hclen = @reader.bits(4) + 4
          if hlit > FIXED_LITERAL_CODES || hdist > DISTANCE_CODES
            raise Omnizip::DecompressionError,
                  "Deflate64 dynamic header out of range: HLIT #{hlit} " \
                  "HDIST #{hdist}"
          end
          code_lengths = read_code_length_lengths(hclen)
          table = HuffmanCoder::DecoderTable.new(code_lengths)
          lengths = read_length_sequence(table, hlit + hdist)
          [lengths[0, hlit], lengths[hlit, hdist]]
        end

        def read_code_length_lengths(hclen)
          lengths = Array.new(CODE_LENGTH_CODES, 0)
          hclen.times do |index|
            lengths[CODE_LENGTH_ORDER[index]] = @reader.bits(3)
          end
          lengths
        end

        def read_length_sequence(table, total)
          lengths = []
          while lengths.length < total
            symbol = table.decode(@reader)
            if symbol <= 15
              lengths << symbol
            else
              append_repeat(lengths, symbol, total)
            end
          end
          lengths
        end

        def append_repeat(lengths, symbol, total)
          count, value = repeat_spec(symbol, lengths)
          if lengths.length + count > total
            raise Omnizip::DecompressionError,
                  "Deflate64 code-length run overflows HLIT+HDIST"
          end
          count.times { lengths << value }
        end

        def repeat_spec(symbol, lengths)
          return repeat_previous(lengths) if symbol == 16
          return [3 + @reader.bits(3), 0] if symbol == 17
          return [11 + @reader.bits(7), 0] if symbol == 18

          raise Omnizip::DecompressionError,
                "invalid Deflate64 code-length symbol #{symbol}"
        end

        def repeat_previous(lengths)
          if lengths.empty?
            raise Omnizip::DecompressionError,
                  "Deflate64 code-length repeat with no previous length"
          end
          [3 + @reader.bits(2), lengths[-1]]
        end

        def read_compressed_block(literal_lengths, distance_lengths)
          literals = HuffmanCoder::DecoderTable.new(literal_lengths)
          distances = HuffmanCoder::DecoderTable.new(distance_lengths)
          loop do
            if @reader.eof?
              raise Omnizip::DecompressionError,
                    "truncated Deflate64 stream inside a block"
            end
            symbol = literals.decode(@reader)
            return if symbol == END_OF_BLOCK

            if symbol < 256
              @output << symbol
            else
              read_match(distances, symbol)
            end
          end
        end

        def read_match(distances, symbol)
          length = match_length(symbol)
          distance_symbol = distances.decode(@reader)
          if distance_symbol >= DISTANCE_CODES
            raise Omnizip::DecompressionError,
                  "invalid Deflate64 distance code #{distance_symbol}"
          end
          distance = DISTANCE_START[distance_symbol] + 1 +
            @reader.bits(DISTANCE_EXTRA_BITS[distance_symbol])
          copy_match(distance, length)
        end

        def match_length(symbol)
          index = symbol - 257
          if index >= LENGTH_START.length
            raise Omnizip::DecompressionError,
                  "invalid Deflate64 length code #{symbol}"
          end
          LENGTH_START[index] + MIN_MATCH_LENGTH +
            @reader.bits(LENGTH_EXTRA_BITS[index])
        end

        def copy_match(distance, length)
          if distance > @output.bytesize
            raise Omnizip::DecompressionError,
                  "Deflate64 distance #{distance} exceeds output so far " \
                  "(#{@output.bytesize} bytes)"
          end
          start = @output.bytesize - distance
          if distance >= length
            @output << @output.byteslice(start, length)
          else
            append_overlapping(start, distance, length)
          end
        end

        def append_overlapping(start, distance, length)
          pattern = @output.byteslice(start, distance)
          repeats, remainder = length.divmod(distance)
          @output << (pattern * repeats)
          @output << pattern.byteslice(0, remainder) if remainder.positive?
        end

        # RFC 1951 bit reader: bits are packed LSB-first within each
        # byte. Reads past the end raise instead of returning zeros.
        class BitReader
          def initialize(data)
            @data = data
            @position = 0
            @limit = data.bytesize * 8
          end

          def bit
            if @position >= @limit
              raise Omnizip::DecompressionError,
                    "truncated Deflate64 stream"
            end
            byte = @data.getbyte(@position >> 3)
            value = (byte >> (@position & 7)) & 1
            @position += 1
            value
          end

          def bits(count)
            value = 0
            count.times { |index| value |= bit << index }
            value
          end

          def align
            @position = ((@position + 7) >> 3) << 3
          end

          def byte_position
            @position >> 3
          end

          def seek_byte(position)
            @position = position * 8
          end

          def eof?
            @position >= @limit
          end
        end
      end
    end
  end
end
