# frozen_string_literal: true

module Omnizip
  module Converter
    # Registry for conversion strategies
    class ConversionRegistry
      BUILTIN_STRATEGY_NAMES = %w[
        ZipToSevenZipStrategy
        SevenZipToZipStrategy
        ExtractRepackStrategy
      ].freeze

      class << self
        # Register a conversion strategy
        # @param strategy_class [Class] Strategy class
        def register(strategy_class)
          list = strategies
          list << strategy_class unless list.include?(strategy_class)
          strategy_class
        end

        # Find strategy for source and target formats
        # @param source [String] Source file path
        # @param target [String] Target file path
        # @return [Class, nil] Strategy class or nil
        def find_strategy(source, target)
          strategies.find { |strategy| strategy.can_convert?(source, target) }
        end

        # Get all registered strategies. Seeded with the built-ins per
        # Ractor; reset drops them for this Ractor only.
        # @return [Array<Class>] List of strategy classes
        def strategies
          Omnizip::RactorState.memo(self, :strategies) do
            BUILTIN_STRATEGY_NAMES.map { |name| Converter.const_get(name) }
          end
        end

        # Check if conversion is supported
        # @param source [String] Source file path
        # @param target [String] Target file path
        # @return [Boolean] True if supported
        def supported?(source, target)
          !find_strategy(source, target).nil?
        end

        # Reset registry (for testing)
        def reset
          Omnizip::RactorState.write(self, :strategies, [])
        end
      end
    end
  end
end
