# frozen_string_literal: true

module Omnizip
  # Ractor compatibility shim for lutaml-model.
  #
  # Lutaml::Model::Attribute.native_value_types memoizes its table in a
  # class instance variable on first use. A non-main Ractor cannot set
  # class ivars, so the first format-spec deserialization there raises
  # Ractor::IsolationError. Replace the method with a frozen shareable
  # constant table built at load time.
  module LutamlRactor
    module AttributeNativeValueTypes
      VALUES = {
        Lutaml::Model::Type::String => true,
        Lutaml::Model::Type::Integer => true,
        Lutaml::Model::Type::Float => true,
        Lutaml::Model::Type::Date => true,
        Lutaml::Model::Type::Time => true,
        Lutaml::Model::Type::DateTime => true,
        Lutaml::Model::Type::Symbol => true,
      }.compare_by_identity.freeze

      def native_value_types
        VALUES
      end
    end

    Lutaml::Model::Attribute.singleton_class.prepend(AttributeNativeValueTypes)

    # Older lutaml-model (e.g. 0.12.11) memoizes Config.instance in a
    # class ivar, which a non-main Ractor cannot read or write. Newer
    # releases implement per-Ractor Config themselves (CONFIG_SLOT);
    # only patch the legacy shape.
    unless Lutaml::Model::Config.const_defined?(:CONFIG_SLOT)
      module ConfigRactorLocal
        def instance
          Omnizip.context.memo(self, :configuration) do
            Lutaml::Model::Configuration.new
          end
        end
      end

      Lutaml::Model::Config.singleton_class.prepend(ConfigRactorLocal)
    end
  end
end
