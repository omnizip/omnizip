# frozen_string_literal: true

require "fileutils"

module Omnizip
  module Extraction
    module Extractors
      # Base class for all archive extractors.
      #
      # Subclasses register the magic-byte types they handle by calling
      # `handles :type, ...` at class-body load time. The base class
      # maintains the registry; new formats are added by creating a new
      # subclass file with a `handles` declaration, with no edits to this
      # file or to any branching logic.
      class Extractor
        class << self
          # Declare which magic-byte types this extractor handles.
          # Called at class-body load time in each subclass. Records the
          # types in a frozen subclass constant as well as the per-Ractor
          # registry, so a fresh Ractor can rebuild the registry for
          # already-loaded extractor classes.
          def handles(*magic_types)
            types = magic_types.map(&:to_sym).freeze
            unless const_defined?(:HANDLED_MAGIC_TYPES, false)
              const_set(:HANDLED_MAGIC_TYPES, types)
            end

            store = Omnizip::RactorState.read(Extractor, :registry)
            unless store
              store = {}
              Omnizip::RactorState.write(Extractor, :registry, store)
            end
            types.each { |type| store[type] = self }
          end

          # Resolve the extractor class for a magic-byte type, or nil if
          # no extractor is registered. Triggers eager load of all
          # extractor subclasses on first use so every `handles`
          # declaration has had a chance to fire.
          def for_magic_type(type)
            store = registry
            return store[type] if store.key?(type)

            eager_load_subclasses!
            Extractors.constants.each do |name|
              klass = Extractors.const_get(name)
              next unless klass.is_a?(Class) && klass < Extractor
              next unless klass.const_defined?(:HANDLED_MAGIC_TYPES, false)

              klass::HANDLED_MAGIC_TYPES.each { |t| store[t] ||= klass }
            end
            store[type]
          end

          # The full type → class registry for this Ractor. Exposed for
          # introspection (specs, debugging). Not for mutation.
          def registry
            store = Omnizip::RactorState.read(Extractor, :registry)
            return store if store

            store = {}
            Omnizip::RactorState.write(Extractor, :registry, store)
            eager_load_subclasses!
            Extractors.constants.each do |name|
              klass = Extractors.const_get(name)
              next unless klass.is_a?(Class) && klass < Extractor
              next unless klass.const_defined?(:HANDLED_MAGIC_TYPES, false)

              klass::HANDLED_MAGIC_TYPES.each { |type| store[type] ||= klass }
            end
            store
          end

          def registered_types
            registry.keys
          end

          # Force-load every autoloaded constant under Extractors so that
          # each subclass's `handles` declaration runs. Idempotent.
          def eager_load_subclasses!
            Extractors.constants.each { |name| Extractors.const_get(name) }
          end

          # Resolve the extractor INSTANCE for a magic-byte type with the
          # native tier engaged when present (the omnizip Backends
          # pattern): the engine handles its formats at native speed and
          # the Ruby extractor remains the fallback; without the engine
          # this is exactly `for_magic_type(type).new(archive)`.
          def resolve(type, archive)
            ruby_class = for_magic_type(type)
            return nil unless ruby_class
            return ruby_class.new(archive) unless Omnizip::Extraction::Native.available?

            NativeExtractor.wrap(ruby_class, archive)
          end
        end

        def initialize(archive)
          @archive = archive
        end

        def extract(_target)
          raise NotImplementedError, "you must implement #extract"
        end

        private

        # Detect inner format of decompressed data and extract it
        # recursively, or write raw output when no extractor matches.
        # Shared by GzipExtractor and XzExtractor.
        def extract_inner(data, target)
          inner_type = FileMagic.detect_bytes(data)

          if inner_type && self.class.for_magic_type(inner_type)
            temp = File.join(target, ".temp_#{Time.now.to_i}_#{rand(1000)}")
            File.binwrite(temp, data)
            self.class.resolve(inner_type, temp).extract(target)
          else
            write_raw_output(data, target)
          end
        ensure
          FileUtils.rm_f(temp) if temp
        end

        def write_raw_output(data, target)
          basename = File.basename(@archive, ".*")
          File.binwrite(File.join(target, basename), data)
        end
      end
    end
  end
end
