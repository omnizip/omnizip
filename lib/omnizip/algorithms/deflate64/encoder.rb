# frozen_string_literal: true

module Omnizip
  module Algorithms
    class Deflate64
      # Wire-format Deflate64 encoder.
      #
      # Tokenizes with the 64 KiB LZ77 window, then emits one final
      # dynamic block (BFINAL/BTYPE, HLIT/HDIST/HCLEN header, Huffman
      # code-length RLE, coded tokens) — the same block strategy as
      # the verified reference encoder. Output is deterministic:
      # package-merge tie-breaking and hash-chain order are fixed.
      class Encoder
        include Constants

        attr_reader :window_size

        # Compress +data+ to raw Deflate64 wire bytes.
        #
        # @param data [String] plaintext
        # @param options [Hash] :level, :window_size
        # @return [String] raw Deflate64 stream
        def self.encode(data, options = {})
          new(nil, options).encode(data)
        end

        def initialize(output_stream, options = {})
          @output_stream = output_stream
          @options = options
          @window_size = options[:window_size] || DICTIONARY_SIZE
        end

        # Compress an input stream to the configured output stream.
        #
        # @param input_stream [IO] plaintext source
        # @return [void]
        def compress(input_stream)
          @output_stream.write(encode(input_stream.read))
        end

        # Compress +data+ and return the raw wire bytes.
        #
        # @param data [String] plaintext
        # @return [String] raw Deflate64 stream
        def encode(data)
          data = data.b
          tokens = LZ77Encoder.new(@window_size, level: @options[:level])
            .find_matches(data)
          BlockWriter.new(tokens).emit
        end

        # LSB-first bit writer: header fields and extra bits are
        # LSB-first, Huffman codes MSB-first (RFC 1951).
        class BitWriter
          def initialize
            @bytes = +"".b
            @accumulator = 0
            @bits = 0
          end

          def put(value, count)
            count.times { |index| push((value >> index) & 1) }
          end

          def put_code(code, length)
            (length - 1).downto(0) { |index| push((code >> index) & 1) }
          end

          def finish
            @bytes << @accumulator if @bits.positive?
            @bytes
          end

          private

          def push(bit)
            @accumulator |= bit << @bits
            @bits += 1
            flush if @bits == 8
          end

          def flush
            @bytes << @accumulator
            @accumulator = 0
            @bits = 0
          end
        end

        # Emits a single dynamic block for a token stream.
        class BlockWriter
          include Constants

          # Length code per match length 3..258 (the standard range;
          # longer matches use code 285).
          LENGTH_CODES_BY_LENGTH = (MIN_MATCH_LENGTH..258).to_h do |length|
            index = (0...28).find do |candidate|
              length <= LENGTH_START[candidate] + MIN_MATCH_LENGTH +
                (1 << LENGTH_EXTRA_BITS[candidate]) - 1
            end
            [length, [257 + index,
                      length - LENGTH_START[index] - MIN_MATCH_LENGTH,
                      LENGTH_EXTRA_BITS[index]]]
          end.transform_values(&:freeze).freeze

          def initialize(tokens)
            @tokens = tokens
            @literal_frequencies = Array.new(LITERAL_CODES, 0)
            @distance_frequencies = Array.new(DISTANCE_CODES, 0)
            count_frequencies
          end

          def emit
            build_tables
            hlit = trimmed_size(@literal_lengths, 257)
            hdist = DISTANCE_CODES
            stream = code_length_stream(hlit, hdist)
            cl_lengths = code_length_lengths(stream)
            cl_codes = HuffmanCoder.canonical_codes(cl_lengths)
            hclen = code_length_table_size(cl_lengths)
            writer = BitWriter.new
            write_header(writer, hlit, hdist, hclen, cl_lengths)
            write_code_lengths(writer, stream, cl_codes)
            write_tokens(writer)
            writer.put_code(*@literal_codes[END_OF_BLOCK])
            writer.finish
          end

          private

          def count_frequencies
            @tokens.each { |token| count_token(token) }
            @literal_frequencies[END_OF_BLOCK] += 1
          end

          def count_token(token)
            if token[:type] == :literal
              @literal_frequencies[token[:value]] += 1
            else
              @literal_frequencies[length_code(token[:length])[0]] += 1
              @distance_frequencies[distance_code(token[:distance])[0]] += 1
            end
          end

          def build_tables
            @literal_lengths = HuffmanCoder.lengths_from_frequencies(
              @literal_frequencies, MAX_CODE_LENGTH
            )
            @distance_lengths = HuffmanCoder.lengths_from_frequencies(
              @distance_frequencies, MAX_CODE_LENGTH
            )
            @distance_lengths[0] = 1 if @distance_lengths.all?(&:zero?)
            @literal_codes = HuffmanCoder.canonical_codes(@literal_lengths)
            @distance_codes = HuffmanCoder.canonical_codes(@distance_lengths)
          end

          def trimmed_size(lengths, minimum)
            size = lengths.length
            size -= 1 while size > minimum && lengths[size - 1].zero?
            size
          end

          def code_length_stream(hlit, hdist)
            lengths = @literal_lengths[0, hlit] + @distance_lengths[0, hdist]
            stream = []
            index = 0
            while index < lengths.length
              run = run_length(lengths, index)
              value = lengths[index]
              index = if value.zero?
                        emit_zero_run(stream, run, index)
                      else
                        emit_value_run(stream, value, run, index)
                      end
            end
            stream
          end

          def run_length(lengths, index)
            run = 1
            run += 1 while index + run < lengths.length &&
                lengths[index + run] == lengths[index]
            run
          end

          def emit_zero_run(stream, run, index)
            run, index = emit_repeat(stream, run, index, 18, 11, 138)
            run, index = emit_repeat(stream, run, index, 17, 3, 10)
            run.times { stream << [0, 0] }
            index + run
          end

          def emit_value_run(stream, value, run, index)
            stream << [value, 0]
            run -= 1
            index += 1
            run, index = emit_repeat(stream, run, index, 16, 3, 6)
            run.times { stream << [value, 0] }
            index + run
          end

          def emit_repeat(stream, run, index, symbol, minimum, maximum)
            while run >= minimum
              count = [run, maximum].min
              stream << [symbol, count - minimum]
              run -= count
              index += count
            end
            [run, index]
          end

          def code_length_lengths(stream)
            frequencies = Array.new(CODE_LENGTH_CODES, 0)
            stream.each { |entry| frequencies[entry.first] += 1 }
            HuffmanCoder.lengths_from_frequencies(
              frequencies, MAX_CODE_LENGTH_BITS
            )
          end

          def code_length_table_size(cl_lengths)
            size = CODE_LENGTH_CODES
            size -= 1 while size > 4 &&
                cl_lengths[CODE_LENGTH_ORDER[size - 1]].zero?
            size
          end

          def write_header(writer, hlit, hdist, hclen, cl_lengths)
            writer.put(1, 1)
            writer.put(BLOCK_TYPE_DYNAMIC, 2)
            writer.put(hlit - 257, 5)
            writer.put(hdist - 1, 5)
            writer.put(hclen - 4, 4)
            CODE_LENGTH_ORDER.first(hclen).each do |order|
              writer.put(cl_lengths[order], 3)
            end
          end

          def write_code_lengths(writer, stream, cl_codes)
            stream.each do |symbol, payload|
              writer.put_code(*cl_codes[symbol])
              writer.put(payload, repeat_extra_bits(symbol))
            end
          end

          def repeat_extra_bits(symbol)
            case symbol
            when 16 then 2
            when 17 then 3
            when 18 then 7
            else 0
            end
          end

          def write_tokens(writer)
            @tokens.each do |token|
              if token[:type] == :literal
                writer.put_code(*@literal_codes[token[:value]])
              else
                write_match(writer, token)
              end
            end
          end

          def write_match(writer, token)
            code, extra, bits = length_code(token[:length])
            writer.put_code(*@literal_codes[code])
            writer.put(extra, bits)
            distance, distance_extra, distance_bits =
              distance_code(token[:distance])
            writer.put_code(*@distance_codes[distance])
            writer.put(distance_extra, distance_bits)
          end

          def length_code(length)
            return LENGTH_CODES_BY_LENGTH[length] if length <= 258

            [285, length - MIN_MATCH_LENGTH, LENGTH_EXTRA_BITS[28]]
          end

          def distance_code(distance)
            value = distance - 1
            DISTANCE_START.each_index do |index|
              base = DISTANCE_START[index]
              bits = DISTANCE_EXTRA_BITS[index]
              return [index, value - base, bits] if value <= base + (1 << bits) - 1
            end
            raise Omnizip::CompressionError,
                  "Deflate64 distance #{distance} exceeds the 64 KiB window"
          end
        end
      end
    end
  end
end
