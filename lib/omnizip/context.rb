# frozen_string_literal: true

module Omnizip
  # Per-Ractor runtime context.
  #
  # Runtime data falls into two categories:
  #
  # * **Global read-only data** — constants, frozen lookup tables and class
  #   definitions. Shared by every Ractor.
  # * **Context data** — everything mutable: registries, lazy caches,
  #   per-Ractor configuration, native probe results and FFI handles. It
  #   lives on the Context of the current Ractor and is isolated from every
  #   other Ractor. A Context is never shared across Ractors; a value can
  #   cross only when it is explicitly safe/shareable on its own (for
  #   example a frozen constant).
  #
  # Within one Ractor (including its threads) the Context is shared, so
  # registries and configuration behave like process-wide state inside that
  # Ractor; across Ractors each Ractor gets its own Context.
  #
  # Use Omnizip.context (Context.current) instead of class or module
  # instance variables for any mutable library state.
  class Context
    STORE_KEY = :__omnizip_context__

    # Storage for engines without Ractor (e.g. JRuby): the whole process
    # is one execution context there, so every thread shares one Context.
    # rubocop:disable-next Style/MutableConstant -- mutable slot by design
    PROCESS_STORAGE = {}
    private_constant :PROCESS_STORAGE

    class << self
      # The Context of the current Ractor.
      def current
        slot = storage
        slot[STORE_KEY] ||= new
      end

      # Whether the caller is the main Ractor (single-Ractor Rubies: true).
      def main?
        return true unless defined?(Ractor)
        return Ractor.main? if Ractor.respond_to?(:main?) # allowed: Ractor.main? exists only from Ruby 3.4

        Ractor.current == Ractor.main
      end

      # Resolve lazily autoloaded constants under Omnizip and the
      # dependency namespaces a Ractor path needs in the main Ractor.
      # Ruby < 3.4 forbids autoload from a non-main Ractor ("require by
      # autoload on non-main Ractor is not supported"), so on those
      # versions call this once before spawning Ractors. Safe to call more
      # than once; a no-op for already-loaded constants.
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

      private

      # Where the current execution context stores its Context: the
      # current Ractor's local storage (Ractor.current[] on Ruby 3.3+,
      # Ractor[] on 3.4), or a single process-wide slot on engines without
      # Ractor.
      def storage
        if defined?(Ractor) && Ractor.respond_to?(:current) && # allowed: Ractor API differs across Ruby versions
            Ractor.current.respond_to?(:[]) # allowed: Ractor#[] exists on 3.3+, Ractor.[] only 3.4+
          Ractor.current
        elsif defined?(Ractor) && Ractor.respond_to?(:[]) # allowed: Ractor.[] exists only from Ruby 3.4
          Ractor
        else
          PROCESS_STORAGE
        end
      end
    end

    def initialize
      @data = {}
    end

    # Read +key+ for +owner+; returns nil when absent.
    def read(owner, key)
      bucket = @data[owner]
      bucket ? bucket[key] : nil
    end

    # Read +key+ for +owner+, storing the block's value on first use.
    def memo(owner, key)
      bucket = @data[owner] ||= {}
      return bucket[key] if bucket.key?(key)

      bucket[key] = yield
    end

    # Write +key+ for +owner+ and return +value+.
    def write(owner, key, value)
      bucket = @data[owner] ||= {}
      bucket[key] = value
    end

    # Remove +key+ from +owner+ (returns the previous value).
    def delete(owner, key)
      @data[owner]&.delete(key)
    end

    # Test whether +key+ is present for +owner+.
    def key?(owner, key)
      bucket = @data[owner]
      bucket ? bucket.key?(key) : false
    end

    # Drop every piece of context state in this Ractor.
    def clear!
      @data.clear
      self
    end
  end
end
