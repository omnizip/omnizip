# frozen_string_literal: true

module Omnizip
  module Password
    class EncryptionRegistry < Omnizip::Registry
      BUILTIN_STRATEGIES = {
        traditional: "Omnizip::Password::ZipCryptoStrategy",
        zip_crypto: "Omnizip::Password::ZipCryptoStrategy",
        winzip_aes: "Omnizip::Password::WinzipAesStrategy",
        aes256: "Omnizip::Password::WinzipAesStrategy",
      }.freeze

      class << self
        def not_found_error_class
          Omnizip::UnknownEncryptionStrategyError
        end

        def label
          "Encryption strategy"
        end

        def create(name, password, **options)
          get(name).new(password, **options)
        end

        private

        def builtin_registered?(key)
          BUILTIN_STRATEGIES.key?(key)
        end

        def resolve_builtin(key)
          const_path = BUILTIN_STRATEGIES[key]
          return nil unless const_path

          klass = Object.const_get(const_path)
          register(key, klass)
          klass
        end
      end
    end
  end
end

Omnizip::Password::EncryptionRegistry.register(:traditional, Omnizip::Password::ZipCryptoStrategy)
Omnizip::Password::EncryptionRegistry.register(:zip_crypto, Omnizip::Password::ZipCryptoStrategy)
Omnizip::Password::EncryptionRegistry.register(:winzip_aes, Omnizip::Password::WinzipAesStrategy)
Omnizip::Password::EncryptionRegistry.register(:aes256, Omnizip::Password::WinzipAesStrategy)
