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
  module Formats
    module Rar
      module Compression
        module PPMd
          # The RAR variant H prediction model: the symbol-keyed context
          # tree the RAR encoder and decoder walk (root context holds
          # every byte; the current context follows the recent symbol
          # history up to the model order).
          #
          # Self-contained: Algorithms::PPMd7::Model, which the RAR
          # module once reused, is now the Rust-parity context-tree
          # model with a different surface. Parameter bounds are shared
          # with it through Algorithms::PPMd7::Constants.
          class Model
            include Omnizip::Algorithms::PPMd7::Constants

            attr_reader :max_order, :root_context, :current_context, :mem_size

            def initialize(max_order = DEFAULT_ORDER, mem_size = DEFAULT_MEM_SIZE)
              validate_parameters(max_order, mem_size)
              @max_order = max_order
              @mem_size = mem_size
              @root_context = Context.new(-1, nil)
              @current_context = @root_context
              @context_history = []
              initialize_root_context
            end

            # Probability of +symbol+ in the deepest context that knows
            # it, or of the escape symbol when no context does.
            def get_symbol_probability(symbol = nil)
              context = find_context_with_symbol(symbol)
              if context && (state = context.find_symbol(symbol))
                {
                  context: context,
                  cumulative_freq: cumulative_frequency(context, symbol),
                  freq: state.freq,
                  total_freq: context.total_freq,
                  escape: false,
                }
              else
                context ||= @root_context
                {
                  context: context,
                  cumulative_freq: escape_cumulative_frequency(context),
                  freq: context.escape_freq,
                  total_freq: context.total_freq,
                  escape: true,
                }
              end
            end

            def update(symbol)
              if @current_context.find_symbol(symbol)
                @current_context.update_symbol(symbol)
              else
                @current_context.add_symbol(symbol)
              end
              update_current_context(symbol)
            end

            def reset
              @root_context = Context.new(-1, nil)
              @current_context = @root_context
              @context_history.clear
              initialize_root_context
            end

            private

            def validate_parameters(max_order, mem_size)
              unless max_order.between?(MIN_ORDER, MAX_ORDER)
                raise ArgumentError,
                      "max_order must be between #{MIN_ORDER} and #{MAX_ORDER}"
              end
              return if mem_size.between?(MIN_MEM_SIZE, MAX_MEM_SIZE)

              raise ArgumentError,
                    "mem_size must be between #{MIN_MEM_SIZE} and #{MAX_MEM_SIZE}"
            end

            def initialize_root_context
              ALPHABET_SIZE.times { |symbol| @root_context.add_symbol(symbol, 1) }
            end

            def find_context_with_symbol(symbol)
              return nil if symbol.nil?

              context = @current_context
              while context
                return context if context.find_symbol(symbol)

                context = context.suffix
              end
              nil
            end

            def cumulative_frequency(context, symbol)
              cum_freq = 0
              context.states.each do |sym, state|
                break if sym >= symbol

                cum_freq += state.freq
              end
              cum_freq
            end

            def escape_cumulative_frequency(context)
              context.sum_freq
            end

            def update_current_context(symbol)
              @context_history.push(symbol)
              @context_history.shift if @context_history.size > @max_order
              @current_context = find_or_create_context(@context_history)
            end

            def find_or_create_context(sequence)
              return @root_context if sequence.empty?

              context = @root_context
              sequence.each_with_index do |_symbol, index|
                suffix = index.zero? ? @root_context : context
                context = Context.new(index, suffix)
              end
              context
            end
          end
        end
      end
    end
  end
end
