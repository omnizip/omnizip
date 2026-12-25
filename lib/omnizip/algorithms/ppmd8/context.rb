# frozen_string_literal: true

# Copyright (C) 2025 Ribose Inc.

module Omnizip
  module Algorithms
    class PPMd8 < PPMdBase
      # PPMd8 Context - Enhanced version with Union types
      #
      # Represents a context node in the PPMd8 model tree.
      # PPMd8 uses optimized memory layout with Union types.
      #
      # Self-contained: PPMd7::Context, which this class once inherited,
      # is now the node of the Rust-parity context tree and has a
      # different surface. PPMd8 itself is served by the Rust engine;
      # the pure-Ruby tier raises RustBackendRequiredError.
      class Context
        include Constants

        ALPHABET_SIZE = 256

        attr_reader :order, :suffix, :states, :sum_freq, :escape_freq
        attr_accessor :num_stats, :flags, :glue_count

        def initialize(order, suffix)
          @order = order
          @suffix = suffix
          @states = {} # symbol => SymbolState
          @sum_freq = 0
          @escape_freq = INIT_ESCAPE_FREQ
          @num_stats = 0
          @flags = 0
          @glue_count = 0
        end

        def find_symbol(symbol)
          @states[symbol]
        end

        def add_symbol(symbol, freq = 1)
          raise ArgumentError, "Symbol already exists" if @states[symbol]

          state = PPMd7::SymbolState.new(symbol, freq)
          @states[symbol] = state
          @sum_freq += freq
          state
        end

        def update_symbol(symbol, increment = 1)
          state = @states[symbol]
          return unless state

          state.freq += increment
          @sum_freq += increment
          rescale_frequencies if @sum_freq > MAX_FREQ
        end

        def total_freq
          @sum_freq + @escape_freq
        end

        def needs_escape?
          @states.size < ALPHABET_SIZE
        end

        def symbols_by_frequency
          @states.values.sort_by { |state| -state.freq }.map(&:symbol)
        end

        def root?
          @suffix.nil?
        end

        def num_symbols
          @states.size
        end

        # PPMd8-specific: Check if context needs memory restoration
        def needs_restoration?
          @glue_count >= GLUE_COUNT_THRESHOLD
        end

        private

        def rescale_frequencies
          @sum_freq = 0
          @states.each_value do |state|
            state.freq = [(state.freq + 1) / 2, 1].max
            @sum_freq += state.freq
          end
        end
      end
    end
  end
end
