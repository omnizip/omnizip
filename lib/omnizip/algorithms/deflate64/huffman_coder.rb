# frozen_string_literal: true

module Omnizip
  module Algorithms
    class Deflate64
      # Huffman machinery for the Deflate64 wire format.
      #
      # Encoding builds length-limited canonical code lengths from
      # symbol frequencies with the package-merge algorithm (the same
      # construction 7-Zip and zlib use to keep codes within 15 bits).
      # Decoding builds a canonical decoder table tolerantly: Deflate
      # streams from real writers may carry incomplete code-length
      # tables (7-Zip builds them with +full=false+), so no strict
      # Kraft equality check is applied — a malformed code instead
      # fails after the 15-bit runaway, like the reference decoder.
      class HuffmanCoder
        include Constants

        # Build canonical code lengths from symbol frequencies.
        #
        # @param frequencies [Array<Integer>] frequency per symbol
        # @param max_bits [Integer] maximum permitted code length
        # @return [Array<Integer>] code length per symbol (0 = unused)
        def self.lengths_from_frequencies(frequencies, max_bits)
          used = frequencies.each_with_index.filter_map do |freq, sym|
            [sym, freq] if freq.positive?
          end
          return Array.new(frequencies.length, 0) if used.empty?
          return single_symbol_lengths(frequencies.length, used[0][0]) if used.one?

          PackageMerger.new(used, max_bits).lengths(frequencies.length)
        end

        # Assign canonical codes from code lengths (RFC 1951 §3.2.2).
        #
        # @param lengths [Array<Integer>] code length per symbol
        # @return [Array<Array(Integer, Integer), nil>] [code, length]
        #   per symbol; nil for unused symbols
        def self.canonical_codes(lengths)
          counts = Array.new(MAX_CODE_LENGTH + 1, 0)
          lengths.each { |len| counts[len] += 1 if len.positive? }
          next_code = build_next_codes(counts)
          codes = Array.new(lengths.length)
          lengths.each_with_index do |len, sym|
            next unless len.positive?

            codes[sym] = [next_code[len], len]
            next_code[len] += 1
          end
          codes
        end

        # @api private
        def self.build_next_codes(counts)
          next_code = Array.new(MAX_CODE_LENGTH + 1, 0)
          code = 0
          1.upto(MAX_CODE_LENGTH) do |bits|
            code = (code + counts[bits - 1]) << 1
            next_code[bits] = code
          end
          next_code
        end
        private_class_method :build_next_codes

        # @api private
        def self.single_symbol_lengths(total, symbol)
          lengths = Array.new(total, 0)
          lengths[symbol] = 1
          lengths
        end
        private_class_method :single_symbol_lengths

        # Package-merge length-limited Huffman construction.
        #
        # Ties are broken deterministically: the initial symbol list
        # sorts by (frequency, symbol), and packages win ties against
        # fresh leaves during each merge.
        class PackageMerger
          def initialize(symbols, max_bits)
            @max_bits = max_bits
            @sorted = symbols.each_with_index
              .sort_by { |(_sym, freq), index| [freq, index] }
              .map(&:first)
            @freqs = []
            @lefts = []
            @rights = []
          end

          def lengths(total_symbols)
            coins = @sorted.map { |sym, freq| add_leaf(freq, sym) }
            (@max_bits - 1).times { coins = merge_level(coins) }
            count_leaf_depths(coins, total_symbols)
          end

          private

          def merge_level(coins)
            packages = pair_up(coins)
            leaves = @sorted.map { |sym, freq| add_leaf(freq, sym) }
            merged = merge_sorted(packages, leaves)
            limit = 2 * (@sorted.length - 1)
            merged.length > limit ? merged[0, limit] : merged
          end

          def pair_up(coins)
            packages = []
            index = 0
            while index + 1 < coins.length
              packages << add_package(coins[index], coins[index + 1])
              index += 2
            end
            packages
          end

          def merge_sorted(packages, leaves)
            merged = []
            pi = 0
            li = 0
            while pi < packages.length && li < leaves.length
              if @freqs[packages[pi]] <= @freqs[leaves[li]]
                merged << packages[pi]
                pi += 1
              else
                merged << leaves[li]
                li += 1
              end
            end
            merged.concat(packages[pi..] || [])
            merged.concat(leaves[li..] || [])
          end

          def add_leaf(freq, symbol)
            index = @freqs.length
            @freqs << freq
            @lefts << symbol
            @rights << nil
            index
          end

          def add_package(left, right)
            index = @freqs.length
            @freqs << (@freqs[left] + @freqs[right])
            @lefts << left
            @rights << right
            index
          end

          def count_leaf_depths(coins, total_symbols)
            lengths = Array.new(total_symbols, 0)
            coins.each do |coin|
              stack = [coin]
              stack = walk(stack, lengths) until stack.empty?
            end
            lengths
          end

          def walk(stack, lengths)
            node = stack.pop
            if @rights[node].nil?
              lengths[@lefts[node]] += 1
            else
              stack.push(@lefts[node], @rights[node])
            end
            stack
          end
        end

        # Canonical Huffman decoder built from code lengths.
        class DecoderTable
          include Constants

          def initialize(lengths)
            @counts = Array.new(MAX_CODE_LENGTH + 1, 0)
            lengths.each { |len| @counts[len] += 1 if len.positive? }
            @symbols = build_symbols(lengths)
          end

          # Decode one symbol; Huffman codes arrive MSB-first.
          #

          def decode(bit_reader)
            code = 0
            first = 0
            index = 0
            1.upto(MAX_CODE_LENGTH) do |length|
              code |= bit_reader.bit
              count = @counts[length]
              if code - count < first
                return symbol_at(index + code - first)
              end

              index += count
              first = (first + count) << 1
              code <<= 1
            end
            raise Omnizip::DecompressionError,
                  "invalid Huffman code (ran past #{MAX_CODE_LENGTH} bits)"
          end

          private

          def build_symbols(lengths)
            offsets = Array.new(MAX_CODE_LENGTH + 1, 0)
            1.upto(MAX_CODE_LENGTH) do |len|
              offsets[len] = offsets[len - 1] + @counts[len - 1]
            end
            used = offsets[MAX_CODE_LENGTH] + @counts[MAX_CODE_LENGTH]
            symbols = Array.new(used, 0)
            lengths.each_with_index do |len, sym|
              next unless len.positive?

              symbols[offsets[len]] = sym
              offsets[len] += 1
            end
            symbols
          end

          def symbol_at(index)
            if index.negative? || index >= @symbols.length
              raise Omnizip::DecompressionError,
                    "invalid Huffman code (symbol index #{index} out of range)"
            end

            @symbols[index]
          end
        end
      end
    end
  end
end
