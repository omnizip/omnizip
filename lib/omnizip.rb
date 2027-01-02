# frozen_string_literal: true

#
# Copyright (C) 2024 Ribose Inc.
#
# This file is part of Omnizip.
#
# Omnizip is a pure Ruby port of 7-Zip compression algorithms.
# Based on the 7-Zip LZMA SDK by Igor Pavlov.
#
# This library is free software; you can redistribute it and/or
# modify it under the terms of the GNU Lesser General Public
# License as published by the Free Software Foundation; either
# version 2.1 of the License, or (at your option) any later version.
#
# See the COPYING file for the complete text of the license.
#

module Omnizip
  autoload :VERSION, "omnizip/version"
  autoload :ENGINE_VERSION, "omnizip/version"
  autoload :Backends, "omnizip/backends"
  autoload :Context, "omnizip/context"
  autoload :LutamlRactor, "omnizip/lutaml_ractor"

  autoload :Error, "omnizip/error"
  autoload :CompressionError, "omnizip/error"
  autoload :DecompressionError, "omnizip/error"
  autoload :RustBackendRequiredError, "omnizip/error"
  autoload :AlgorithmNotFoundError, "omnizip/error"
  autoload :UnknownAlgorithmError, "omnizip/error"
  autoload :UnknownChecksumError, "omnizip/error"
  autoload :UnknownFilterError, "omnizip/error"
  autoload :UnknownEncryptionStrategyError, "omnizip/error"
  autoload :ConversionNotSupportedError, "omnizip/error"
  autoload :UnsupportedFormatError, "omnizip/error"
  autoload :FormatError, "omnizip/error"
  autoload :InvalidArchiveError, "omnizip/error"
  autoload :IOOperationError, "omnizip/error"
  autoload :IOError, "omnizip/error"
  autoload :ChecksumError, "omnizip/error"
  autoload :OptimizationNotFoundError, "omnizip/error"
  autoload :ProgressError, "omnizip/error"
  autoload :ETAError, "omnizip/error"
  autoload :NotLicensedError, "omnizip/error"
  autoload :RarNotAvailableError, "omnizip/error"

  autoload :Registry, "omnizip/registry"
  autoload :Algorithm, "omnizip/algorithm"
  autoload :AlgorithmRegistry, "omnizip/algorithm_registry"
  autoload :OptimizationRegistry, "omnizip/optimization_registry"
  autoload :ChecksumRegistry, "omnizip/checksum_registry"
  autoload :FilterRegistry, "omnizip/filter_registry"
  autoload :DictionarySizeLimit, "omnizip/dictionary_size_limit"

  autoload :Filter, "omnizip/filter"
  autoload :FilterPipeline, "omnizip/filter_pipeline"

  autoload :Buffer, "omnizip/buffer"
  autoload :Pipe, "omnizip/pipe"
  autoload :Streaming, "omnizip/streaming"
  autoload :Chunked, "omnizip/chunked"
  autoload :Temp, "omnizip/temp"
  autoload :FileType, "omnizip/file_type"
  autoload :Profile, "omnizip/profile"
  autoload :ETA, "omnizip/eta"
  autoload :Progress, "omnizip/progress"
  autoload :Metadata, "omnizip/metadata"
  autoload :Entry, "omnizip/entry"
  autoload :Converter, "omnizip/converter"
  autoload :LinkHandler, "omnizip/link_handler"
  autoload :Parity, "omnizip/parity"
  autoload :Parallel, "omnizip/parallel"
  autoload :Platform, "omnizip/platform"
  autoload :Profiler, "omnizip/profiler"
  autoload :Commands, "omnizip/commands"
  autoload :CliOutputFormatter, "omnizip/cli/output_formatter"
  autoload :Cli, "omnizip/cli"

  # Implementation namespaces. Each namespace file declares autoloads
  # for its concrete classes. The classes self-register with their
  # registry on load (see lib/omnizip/algorithms/lzma.rb etc.).
  autoload :Algorithms, "omnizip/algorithms"
  autoload :Filters, "omnizip/filters"
  autoload :Checksums, "omnizip/checksums"
  autoload :IO, "omnizip/io"
  autoload :Crypto, "omnizip/crypto"
  autoload :Formats, "omnizip/formats"
  autoload :Zip, "omnizip/zip"
  autoload :Extraction, "omnizip/extraction"
  autoload :Implementations, "omnizip/implementations"
  autoload :ArchiveHandler, "omnizip/archive_handler"
  autoload :ArchiveHandlers, "omnizip/archive_handlers"
  autoload :Archive, "omnizip/archive"
  autoload :Password, "omnizip/password"
  # The class lives at the top level of omnizip/password.rb; without
  # this entry, referencing it does not trigger the Password autoload
  autoload :PasswordError, "omnizip/password"
  autoload :Convenience, "omnizip/convenience"
end

module Omnizip
  module Models
    autoload :AlgorithmMetadata, "omnizip/models/algorithm_metadata"
    autoload :AttributeApply, "omnizip/models/attribute_apply"
    autoload :CompressionOptions, "omnizip/models/compression_options"
    autoload :PerformanceResult, "omnizip/models/performance_result"
    autoload :ProfileReport, "omnizip/models/profile_report"
    autoload :OptimizationSuggestion, "omnizip/models/optimization_suggestion"
    autoload :ProgressOptions, "omnizip/models/progress_options"
    autoload :ETAResult, "omnizip/models/eta_result"
    autoload :FilterConfig, "omnizip/models/filter_config"
    autoload :FilterChain, "omnizip/models/filter_chain"
    autoload :ParallelOptions, "omnizip/models/parallel_options"
    autoload :SplitOptions, "omnizip/models/split_options"
    autoload :ConversionOptions, "omnizip/models/conversion_options"
    autoload :ConversionResult, "omnizip/models/conversion_result"
    autoload :ExtractionRule, "omnizip/models/extraction_rule"
    autoload :MatchResult, "omnizip/models/match_result"
  end
end

module Omnizip
  module Platform
    autoload :NtfsStreams, "omnizip/platform/ntfs_streams"
  end

  module Implementations
    autoload :SevenZip, "omnizip/implementations/seven_zip"
    autoload :XZUtils, "omnizip/implementations/xz_utils"
    autoload :Rust, "omnizip/implementations/rust"

    module SevenZip
      module LZMA
        autoload :StateMachine,
                 "omnizip/implementations/seven_zip/lzma/state_machine"
        autoload :MatchFinder,
                 "omnizip/implementations/seven_zip/lzma/match_finder"
        autoload :Encoder, "omnizip/implementations/seven_zip/lzma/encoder"
        autoload :Decoder, "omnizip/implementations/seven_zip/lzma/decoder"
        autoload :RangeEncoder,
                 "omnizip/implementations/seven_zip/lzma/range_encoder"
        autoload :RangeDecoder,
                 "omnizip/implementations/seven_zip/lzma/range_decoder"
      end

      module LZMA2
        autoload :Encoder, "omnizip/implementations/seven_zip/lzma2/encoder"
      end
    end

    module XZUtils
      module LZMA2
        autoload :Encoder, "omnizip/implementations/xz_utils/lzma2/encoder"
      end
    end
  end
end

# Trigger autoload of Convenience so its methods are available on the
# Omnizip module (it calls `extend Convenience` at the bottom of the
# file). Without this, Omnizip.compress_file and friends would not be
# defined until the first manual reference.
Omnizip::Convenience

module Omnizip
  # The engine version this gem release bundles or targets. The gem's own
  # SemVer is Omnizip::VERSION; a runtime-only iteration bumps VERSION's
  # patch while ENGINE_VERSION stays on the engine release.
  def self.engine_version
    ENGINE_VERSION
  end

  # The current Ractor's runtime context: where all mutable library
  # state lives (registries, caches, configuration, native probes).
  # Global read-only data (constants, frozen tables, classes) is shared
  # by every Ractor; context is isolated per Ractor.
  def self.context
    Context.current
  end

  # Prepare the library for use from non-main Ractors. Ruby 3.3 and
  # earlier cannot autoload constants inside a Ractor, so call this in
  # the main Ractor first on those versions; Ruby 3.4+ needs no warm-up
  # except for the pieces a worker Ractor can never load itself:
  #
  # * format plugins — RubyGems lookup and file loading are main-Ractor
  #   work, so the file list is snapshotted and the plugins loaded here;
  # * the ffi gem and the FfiLibrary binding — the cdylib binding,
  #   Ractor-safe on every engine — loaded here so Ruby 3.3 workers
  #   can build their own handle;
  # * the native extensions — marked Ractor-safe at init, they have to be
  #   required on the main Ractor for Ruby 3.3 workers to use them.
  def self.preload_for_ractor!
    Context.preload!
    Formats::PluginManager.instance.discover_plugins
    Implementations::Rust::FfiLibrary
    begin
      require "ffi" unless defined?(::FFI::DynamicLibrary)
    rescue LoadError
      # No ffi gem: worker Ractors stay on the pure-Ruby tier.
      nil
    end
    Formats::Native.available?
    Extraction::Native.available?
    nil
  end
end
