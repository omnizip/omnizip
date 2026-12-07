# frozen_string_literal: true

module Omnizip
  module Algorithms
    class Deflate64
      # LZ77 tokenizer with a 64 KiB sliding window.
      #
      # Produces the +{type: :literal, value:}+ and
      # +{type: :match, length:, distance:}+ tokens consumed by the
      # wire-format encoder. Hash chains are bounded and every table
      # slot is deterministic, so identical input always yields
      # identical tokens (and therefore identical output).
      class LZ77Encoder
        include Constants

        attr_reader :window_size

        def initialize(window_size = DICTIONARY_SIZE, options = {})
          @window_size = window_size
          @chain_length = chain_length_for(options[:level])
        end

        # Tokenize +data+.
        #
        # @param data [String] input bytes
        # @return [Array<Hash>] literal/match tokens
        def find_matches(data)
          data = data.b
          size = data.bytesize
          head = Array.new(HASH_SIZE, -1)
          prev = Array.new(@window_size, -1)
          tokens = []
          pos = 0
          while pos < size
            match = find_longest_match(data, pos, head, prev)
            if match
              tokens << { type: :match, length: match[0],
                          distance: match[1] }
              insert_range(data, pos, match[0], head, prev)
              pos += match[0]
            else
              tokens << { type: :literal, value: data.getbyte(pos) }
              insert_at(data, pos, head, prev)
              pos += 1
            end
          end
          tokens
        end

        private

        def chain_length_for(level)
          level = 6 if level.nil?
          level = level.clamp(0, 9)
          [16, 24, 32, 48, 64, 96, 128, 160, 192, MAX_CHAIN_LENGTH][level]
        end

        def insert_range(data, pos, length, head, prev)
          length.times { |offset| insert_at(data, pos + offset, head, prev) }
        end

        def insert_at(data, pos, head, prev)
          return if pos + MIN_MATCH_LENGTH > data.bytesize

          hash = hash_at(data, pos)
          prev[pos % @window_size] = head[hash]
          head[hash] = pos
        end

        # @return [Array(Integer, Integer), nil] [length, distance]
        def find_longest_match(data, pos, head, prev)
          return nil if pos + MIN_MATCH_LENGTH > data.bytesize

          candidate = head[hash_at(data, pos)]
          best_length = MIN_MATCH_LENGTH - 1
          best = nil
          chain = 0
          while candidate >= 0 && chain < @chain_length
            distance = pos - candidate
            break if distance > MAX_DISTANCE
            break if best && best_length >= max_length_at(data, pos)

            if worth_comparing?(data, pos, candidate, best_length)
              length = match_length(data, pos, candidate)
              if length > best_length
                best_length = length
                best = [length, distance]
                break if length >= NICE_MATCH
              end
            end
            candidate = prev[candidate % @window_size]
            chain += 1
          end
          best
        end

        def max_length_at(data, pos)
          [MAX_MATCH_LENGTH, data.bytesize - pos].min
        end

        def worth_comparing?(data, pos, candidate, best_length)
          best_length.zero? ||
            data.getbyte(pos + best_length) == data.getbyte(candidate + best_length)
        end

        def match_length(data, pos, candidate)
          limit = max_length_at(data, pos)
          length = 0
          length += 1 while length < limit &&
              data.getbyte(pos + length) == data.getbyte(candidate + length)
          length
        end

        def hash_at(data, pos)
          hash = 0
          MIN_MATCH_LENGTH.times do |offset|
            hash = ((hash << HASH_SHIFT) ^ data.getbyte(pos + offset)) &
              (HASH_SIZE - 1)
          end
          hash
        end
      end
    end
  end
end
