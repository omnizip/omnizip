# frozen_string_literal: true

require "securerandom"

module Omnizip
  module Formats
    module LIT
      # Generates GUIDs for LIT files
      class GuidGenerator
        # Generate a random GUID
        #
        # @return [String] 16-byte random GUID
        def self.generate
          SecureRandom.random_bytes(16)
        end
      end
    end
  end
end
