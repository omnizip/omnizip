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
      # One context node of the PPMd context tree: the symbols seen in
      # this context with their frequencies (insertion order — it is
      # part of the coded stream, so it must not change), the escape
      # frequency, child contexts keyed by the byte that led to them,
      # and the suffix (shorter-context) link.
      class Context
        # The null node id (the arena's slot 0).
        NULL = 0

        attr_accessor :freqs, :total, :escape_freq, :children, :suffix, :last_used

        def initialize
          @freqs = []
          @total = 0
          @escape_freq = Constants::INIT_ESCAPE_FREQ
          @children = []
          @suffix = NULL
          @last_used = 0
        end

        # Find +symbol+ in this context: [index, frequency] or nil.
        def find_symbol(symbol)
          index = @freqs.index { |entry| entry.symbol == symbol }
          index ? [index, @freqs[index].freq] : nil
        end

        # The child node reached by +byte+, or NULL.
        def child(byte)
          pair = @children.find { |(label, _)| label == byte }
          pair ? pair[1] : NULL
        end

        # Record one observation of +symbol+ in this context.
        def add_observation(symbol)
          entry = @freqs.find { |state| state.symbol == symbol }
          if entry
            entry.freq += 1 if entry.freq < Constants::MAX_FREQ_STAT
          elsif @freqs.length < Constants::ALPHABET_SIZE
            @freqs << SymbolState.new(symbol, 1)
          end
          @total += 1
          rescale if @total >= Constants::RESCALE_THRESHOLD
        end

        def num_symbols
          @freqs.length
        end

        # Halve every frequency (minimum 1) once the total reaches the
        # rescale threshold.
        def rescale
          new_total = 0
          @freqs.each do |entry|
            entry.freq = [entry.freq / 2, 1].max
            new_total += entry.freq
          end
          @total = new_total
          @escape_freq = [@escape_freq / 2, 1].max
        end
      end
    end
  end
end
