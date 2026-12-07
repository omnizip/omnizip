# frozen_string_literal: true

module Omnizip
  module Algorithms
    class Deflate64
      # Constants for the PKWARE Deflate64 (ZIP method 9) wire format.
      #
      # Deflate64 shares RFC 1951's block structure, fixed tables and
      # dynamic header; only the length/distance alphabets extend:
      # the 32-entry distance alphabet reaches a 64 KiB window and
      # length code 285 carries 16 extra bits. Tables are 0-based
      # exactly like 7-Zip's DeflateConst.h, so the wire value is
      # +base + extra+ (+1 for distances).
      module Constants
        # Dictionary/window size: 64 KiB (vs 32 KiB in standard Deflate)
        DICTIONARY_SIZE = 65_536

        # Match constraints. Code 285 covers lengths 3..65_538 (16
        # extra bits); the tokenizer caps at the same ceiling.
        MIN_MATCH_LENGTH = 3
        MAX_MATCH_LENGTH = 65_538
        MAX_DISTANCE = DICTIONARY_SIZE

        # Alphabets
        LITERAL_CODES = 286
        DISTANCE_CODES = 32
        FIXED_LITERAL_CODES = 288
        CODE_LENGTH_CODES = 19

        # Code-length limits (RFC 1951)
        MAX_CODE_LENGTH = 15
        MAX_CODE_LENGTH_BITS = 7

        # Length-code bases and extra-bit counts, indexed by
        # (code - 257). Index 28 is the Deflate64 extension: 7-Zip's
        # kLenStart64/kLenDirectBits64 give it base 0 with 16 extra
        # bits, i.e. lengths 3 + extra = 3..65_538. (Standard Deflate
        # instead pins code 285 to a fixed length of 258.)
        LENGTH_START = [
          0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24,
          28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 0
        ].freeze

        LENGTH_EXTRA_BITS = [
          0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3,
          3, 4, 4, 4, 4, 5, 5, 5, 5, 16
        ].freeze

        # Distance-code bases and extra-bit counts (0-based: wire
        # distance = base + extra + 1). Codes 0..28 are standard;
        # 29 covers 24_577..32_768, 30 covers 32_769..49_152 and 31
        # covers 49_153..65_536. 7-Zip's kDistStart/kDistDirectBits.
        DISTANCE_START = [
          0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128,
          192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096,
          6144, 8192, 12_288, 16_384, 24_576, 32_768, 49_152
        ].freeze

        DISTANCE_EXTRA_BITS = [
          0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
          8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14
        ].freeze

        # The order code-length code lengths are transmitted in
        # (RFC 1951 §3.2.7).
        CODE_LENGTH_ORDER = [
          16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2,
          14, 1, 15
        ].freeze

        # Block types
        BLOCK_TYPE_STORED = 0
        BLOCK_TYPE_FIXED = 1
        BLOCK_TYPE_DYNAMIC = 2

        # End-of-block symbol
        END_OF_BLOCK = 256

        # Hash table size for the LZ77 match finder
        HASH_SIZE = 65_536
        HASH_SHIFT = 5

        # Match search limits
        MAX_CHAIN_LENGTH = 128
        GOOD_MATCH = 32
        NICE_MATCH = 1024
      end
    end
  end
end
