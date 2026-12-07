# frozen_string_literal: true

#
# Copyright (C) 2025 Ribose Inc.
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
  # Ceiling for the dictionary size a decoder will honor.
  #
  # Each container states its own legal maximum (the LZMA header field is
  # 32 bits wide; the LZMA2 property byte tops out at UINT32_MAX; lzip
  # allows 512 MiB). A stream's declaration is honored up to that maximum:
  # the sliding window grows with the bytes actually decoded, so a large
  # declaration on a small stream costs no memory.
  #
  # OMNIZIP_MAX_DICT_SIZE opts into a stricter, protective ceiling. It is a
  # byte count; when a stream declares more than the ceiling, decoding
  # refuses to start instead of silently reading against a smaller window.
  module DictionarySizeLimit
    ENV_VARIABLE = "OMNIZIP_MAX_DICT_SIZE"

    module_function

    # Validate a declared dictionary size against the format maximum and
    # the configured protective ceiling.
    #
    # @param declared [Integer] Dictionary size stated by the stream, in bytes
    # @param format [String] Format description for the error message
    # @param maximum [Integer] The format's legal maximum, in bytes
    # @return [Integer] The declared size, unchanged
    # @raise [Omnizip::DecompressionError] If the declaration exceeds either limit
    def validate!(declared, format:, maximum:)
      if declared > maximum
        raise Omnizip::DecompressionError,
              "#{format} declares a #{describe(declared)} dictionary, " \
              "above the format maximum of #{describe(maximum)}"
      end

      cap = configured_cap
      if cap && declared > cap
        raise Omnizip::DecompressionError,
              "#{format} declares a #{describe(declared)} dictionary, " \
              "above the configured limit of #{describe(cap)} " \
              "(#{ENV_VARIABLE}=#{cap})"
      end

      declared
    end

    # The protective ceiling configured through the environment.
    #
    # @return [Integer, nil] Ceiling in bytes, or nil when none is configured
    # @raise [ArgumentError] If the variable holds something other than a
    #   positive byte count
    def configured_cap
      raw = ENV.fetch(ENV_VARIABLE, nil)
      return nil if raw.nil? || raw.empty?

      cap = Integer(raw, exception: false)
      unless cap&.positive?
        raise ArgumentError,
              "#{ENV_VARIABLE} must be a positive byte count, got #{raw.inspect}"
      end

      cap
    end

    # Describe a size in bytes and MiB for error messages.
    #
    # @param size [Integer] Size in bytes
    # @return [String] Human-readable size
    def describe(size)
      "#{size} bytes (#{(size.to_f / (1 << 20)).round(1)} MiB)"
    end
  end
end
