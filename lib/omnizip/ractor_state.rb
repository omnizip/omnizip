# frozen_string_literal: true

module Omnizip
  # Per-Ractor mutable state.
  #
  # Ruby forbids non-main Ractors from writing class or module instance
  # variables, and forbid them from reading unshareable ones. Library
  # state that is naturally ractor-local — registries, lazy caches,
  # per-ractor configuration, the FFI handle — lives here instead, keyed
  # by owner and attribute name in the current Ractor's local storage.
  #
  # Within one Ractor (including its threads) the state is shared exactly
  # like a class ivar; across Ractors each gets its own copy, so no
  # lock or shareable object is needed.
  module RactorState
    STORE_KEY = :__omnizip_ractor_state

    class << self
      # The current Ractor's state hash (thread-local fallback on Rubies
      # without Ractor-local storage).
      def store
        if defined?(Ractor) && Ractor.respond_to?(:current) && # allowed: Ractor API differs across Ruby versions
            Ractor.current.respond_to?(:[]) # allowed: Ractor#[] exists on 3.3+, Ractor.[] only 3.4+
          Ractor.current[STORE_KEY] ||= {}
        elsif defined?(Ractor) && Ractor.respond_to?(:[]) # allowed: Ractor.[] exists only from Ruby 3.4
          Ractor[STORE_KEY] ||= {}
        else
          Thread.current[STORE_KEY] ||= {}
        end
      end

      # Read +key+ for +owner+; returns nil when absent.
      def read(owner, key)
        bucket = store[owner]
        bucket ? bucket[key] : nil
      end

      # Read +key+ for +owner+, storing the block's value on first use.
      def memo(owner, key)
        bucket = store[owner] ||= {}
        return bucket[key] if bucket.key?(key)

        bucket[key] = yield
      end

      # Write +key+ for +owner+ and return +value+.
      def write(owner, key, value)
        bucket = store[owner] ||= {}
        bucket[key] = value
      end

      # Remove +key+ from +owner+ (returns the previous value).
      def delete(owner, key)
        store[owner]&.delete(key)
      end

      # Test whether +key+ is present for +owner+.
      def key?(owner, key)
        bucket = store[owner]
        bucket ? bucket.key?(key) : false
      end

      # Whether the caller is the main Ractor (single-Ractor Rubies: true).
      def main?
        return true unless defined?(Ractor)
        return Ractor.main? if Ractor.respond_to?(:main?) # allowed: Ractor.main? exists only from Ruby 3.4

        Ractor.current == Ractor.main
      end

      # Resolve every lazily autoloaded constant under Omnizip in the
      # main Ractor. Ruby < 3.4 forbids autoload from a non-main Ractor
      # ("require by autoload on non-main Ractor is not supported"), so
      # on those versions call this once before spawning Ractors. Safe
      # to call more than once; a no-op for already-loaded constants.
      def preload!
        return nil unless defined?(Ractor)

        module_name = Module.instance_method(:name)
        visited = {}.compare_by_identity
        # Only the namespaces a Ractor path needs. Walking all of Lutaml
        # would autoload optional adapters (e.g. Lutaml::Store::Source::Zip,
        # which requires rubyzip and reopens the rubyzip-compat Zip::*
        # classes).
        roots = ["Omnizip", "Lutaml::Model", "Thor"].freeze
        walk = lambda do |mod|
          next if visited[mod]

          visited[mod] = true
          mod.constants(false).each do |name|
            begin
              value = if mod.autoload?(name)
                        mod.const_get(name)
                      else
                        mod.const_get(name, false)
                      end
            rescue LoadError, StandardError, NotImplementedError
              next
            end
            next unless value.is_a?(Module)

            full = begin
              module_name.bind_call(value)
            rescue StandardError
              nil
            end
            walk.call(value) if full && roots.any? { |root| full.start_with?(root) }
          end
        end
        walk.call(Omnizip)
        # lutaml-model and thor are dependencies loaded by the walk; resolve
        # their own autoloads as well (Ruby < 3.4 cannot autoload in a Ractor).
        roots.drop(1).each do |root_name|
          root_mod = begin
            Object.const_get(root_name)
          rescue NameError
            next
          end
          walk.call(root_mod) if root_mod.is_a?(Module)
        end
        nil
      end
    end
  end
end
