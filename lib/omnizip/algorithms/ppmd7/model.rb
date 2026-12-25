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
      # The PPMd7 prediction model: a context tree over the recent byte
      # history, coded symbol by symbol through the binary arithmetic
      # coder. A faithful port of the Rust engine's `PpmModel`
      # (omnizip-rs `ppmd::ppmd7::model`), so the pure-Ruby tier
      # produces and consumes exactly the engine's bitstream.
      #
      # Per symbol, the deepest existing context is tried first: each of
      # its symbols is coded as "is it this one?" with probability
      # freq / remaining; when none matches, the context's escape
      # counter is bumped, its symbols are excluded, and the suffix
      # (shorter) context is tried. A symbol no context knows is coded
      # as eight raw bits at probability one half.
      class Model
        include Constants

        DEFAULT_ORDER = Constants::DEFAULT_ORDER
        DEFAULT_MEM_SIZE = Constants::DEFAULT_MEM_SIZE

        attr_reader :max_order, :mem_size, :tree, :position

        # +mem_size+ is the node-arena budget in bytes. When
        # +input_len+ is known, the arena is additionally capped at the
        # number of nodes the input can reach (2 + len * order), so a
        # large budget never allocates beyond the input's reach — the
        # engine's rule, kept so both tiers behave identically.
        def initialize(max_order = DEFAULT_ORDER, mem_size = DEFAULT_MEM_SIZE, input_len = nil)
          order = max_order.clamp(MIN_ORDER, MAX_ORDER)
          budget_nodes = mem_size / BYTES_PER_NODE
          nodes = budget_nodes
          if input_len
            reachable = 2 + (input_len * order)
            nodes = [budget_nodes, reachable].min
          end
          nodes = [nodes, MIN_MAX_NODES].max
          @max_order = order
          @mem_size = mem_size
          @tree = ContextTree.new(order, nodes)
          @history = Array.new(order, 0)
          @head = 0
          @history_len = 0
          @position = 0
        end

        # Forget everything learned; the arena is reused.
        def reset
          @tree.reset
          @head = 0
          @history_len = 0
          @position = 0
        end

        def utilisation
          @tree.utilisation
        end

        def encode_byte(enc, byte)
          scratch = context_bytes
          current = @tree.walk(scratch)[0]
          excluded = Array.new(ALPHABET_SIZE, false)
          resolved = false

          until current == ContextTree::NULL
            node = @tree.node(current)
            snapshot = node.freqs.map { |entry| [entry.symbol, entry.freq] }
            active = snapshot.reject { |symbol, _| excluded[symbol] }

            if active.empty?
              nxt = node.suffix
              break if nxt == ContextTree::NULL || nxt == current

              current = nxt
              next
            end

            weight = active.sum { |_, freq| freq }
            remaining = weight + [node.escape_freq, 1].max
            hit = active.index { |symbol, _| symbol == byte }

            if hit
              active.each_with_index do |(_symbol, freq), index|
                prob = PPMd7.scaled_prob(freq, remaining)
                if index == hit
                  enc.encode_bit(prob, true)
                  break
                end
                enc.encode_bit(prob, false)
                remaining -= freq
              end
              resolved = true
              break
            end

            active.each do |(_symbol, freq)|
              enc.encode_bit(PPMd7.scaled_prob(freq, remaining), false)
              remaining -= freq
            end
            snapshot.each { |pair| excluded[pair[0]] = true }
            node.escape_freq += 1
            nxt = node.suffix
            break if nxt == ContextTree::NULL || nxt == current

            current = nxt
          end

          unless resolved
            8.times do |i|
              enc.encode_bit(PROB_SCALE / 2, (byte >> (7 - i)) & 1 == 1)
            end
          end

          learn(byte)
        end

        def decode_byte(dec)
          scratch = context_bytes
          current = @tree.walk(scratch)[0]
          excluded = Array.new(ALPHABET_SIZE, false)
          resolved = nil

          until current == ContextTree::NULL
            node = @tree.node(current)
            snapshot = node.freqs.map { |entry| [entry.symbol, entry.freq] }
            active = snapshot.reject { |symbol, _| excluded[symbol] }

            if active.empty?
              nxt = node.suffix
              break if nxt == ContextTree::NULL || nxt == current

              current = nxt
              next
            end

            weight = active.sum { |_, freq| freq }
            remaining = weight + [node.escape_freq, 1].max
            found = nil
            active.each do |(symbol, freq)|
              prob = PPMd7.scaled_prob(freq, remaining)
              if dec.decode_bit(prob)
                found = symbol
                break
              end
              remaining -= freq
            end

            if found
              resolved = found
              break
            end

            snapshot.each { |pair| excluded[pair[0]] = true }
            node.escape_freq += 1
            nxt = node.suffix
            break if nxt == ContextTree::NULL || nxt == current

            current = nxt
          end

          byte = if resolved
                   resolved
                 else
                   value = 0
                   8.times do |i|
                     bit = dec.decode_bit(PROB_SCALE / 2)
                     value |= 1 << (7 - i) if bit
                   end
                   value
                 end

          learn(byte)
          byte
        end

        private

        # The current context, most recent byte first, up to the order.
        def context_bytes
          return [] if @history_len.zero?

          take = [@max_order, @history_len].min
          cap = @history.length
          Array.new(take) { |i| @history[(@head + cap - 1 - i) % cap] }
        end

        # Record +byte+ in every suffix context of the current history
        # and advance the history ring.
        def learn(byte)
          @tree.add_to_all_suffixes(context_bytes, byte, @position)
          @position += 1
          return if @history.empty?

          @history[@head] = byte
          @head = (@head + 1) % @history.length
          @history_len += 1 if @history_len < @history.length
        end
      end
    end
  end
end
