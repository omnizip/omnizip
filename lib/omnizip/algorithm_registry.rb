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
  class AlgorithmRegistry < Omnizip::Registry
    BUILTIN_ALGORITHMS = {
      lzma: "Omnizip::Algorithms::LZMA",
      lzma2: "Omnizip::Algorithms::LZMA2",
      ppmd7: "Omnizip::Algorithms::PPMd7",
      ppmd8: "Omnizip::Algorithms::PPMd8",
      bzip2: "Omnizip::Algorithms::BZip2",
      deflate: "Omnizip::Algorithms::Deflate",
      deflate64: "Omnizip::Algorithms::Deflate64",
      zstandard: "Omnizip::Algorithms::Zstandard",
    }.freeze

    class << self
      def not_found_error_class
        Omnizip::UnknownAlgorithmError
      end

      def label
        "Algorithm"
      end

      # All builtin algorithms register lazily, so the plain storage
      # keys are empty until each algorithm is first used. Listing
      # (e.g. the CLI's `omnizip list`) must show the builtins too.
      def available
        (super + BUILTIN_ALGORITHMS.keys).uniq
      end

      def register(name, klass)
        raise ArgumentError, "Algorithm name cannot be nil" if name.nil?
        raise ArgumentError, "Algorithm class cannot be nil" if klass.nil?

        super
      end

      private

      # Built-in lookups are driven by the frozen BUILTIN_ALGORITHMS
      # table rather than load-time trigger procs, so every Ractor can
      # resolve them without sharing a proc or writing a class ivar.
      def builtin_registered?(key)
        BUILTIN_ALGORITHMS.key?(key)
      end

      def resolve_builtin(key)
        const_path = BUILTIN_ALGORITHMS[key]
        return nil unless const_path

        klass = Object.const_get(const_path)
        synchronize { storage[key] ||= klass }
        klass
      end
    end
  end
end
