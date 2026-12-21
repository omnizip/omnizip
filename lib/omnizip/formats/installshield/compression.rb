# frozen_string_literal: true

module Omnizip
  module Formats
    module InstallShield
      # Compression types used by InstallShield cabinet extraction
      #
      # InstallShield stores files either uncompressed (stored) or as a
      # sequence of two-byte length-prefixed DEFLATE chunks. The latter is the
      # same DEFLATE/RFC 1951 family as MSZIP, so it is exposed as type 1.
      # LZX (type 2) is supported for chunked streams through Omnizip::Formats's LZX
      # decompressor when explicitly requested by the caller.
      module Compression
        STORED = Constants::INSTALLSHIELD_COMP_STORED
        MSZIP = Constants::INSTALLSHIELD_COMP_MSZIP
        LZX = Constants::INSTALLSHIELD_COMP_LZX

        NAMES = {
          STORED => "stored",
          MSZIP => "mszip",
          LZX => "lzx",
        }.freeze

        class << self
          # Human-readable name for a compression type
          #
          # @param type [Integer] Compression type
          # @return [String]
          def name(type)
            NAMES.fetch(type, "unknown")
          end

          # Convert a symbolic or numeric compression type
          #
          # @param value [Symbol, String, Integer] Compression type
          # @return [Integer]
          # @raise [Omnizip::Formats::UnsupportedFormatError] if the type is unknown
          def coerce(value)
            return value if NAMES.key?(value)

            symbol = value.to_s.downcase.to_sym
            case symbol
            when :stored, :none, :store then STORED
            when :mszip, :deflate then MSZIP
            when :lzx then LZX
            else
              raise UnsupportedFormatError,
                    "Unsupported InstallShield compression type: #{value.inspect}"
            end
          end

          # Ensure a compression type is one of the supported values
          #
          # @param type [Integer] Compression type
          # @return [Integer]
          # @raise [Omnizip::Formats::UnsupportedFormatError] if the type is unknown
          def validate!(type)
            return type if NAMES.key?(type)

            raise UnsupportedFormatError,
                  "Unsupported InstallShield compression type: #{type.inspect}"
          end
        end
      end
    end
  end
end
