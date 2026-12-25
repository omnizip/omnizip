# frozen_string_literal: true

# Copyright (C) 2025 Ribose Inc.
#
# Permission is hereby granted, free of charge, to any person obtaining a
# copy of this software and associated documentation files (the "Software"),
# to deal in the Software without restriction, including without limitation
# the rights to use, copy, modify, merge, publish, distribute, sublicense,
# and/or sell copies of the Software, and to permit persons to whom the
# Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included
# in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
# THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
# FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.

module Omnizip
  module Algorithms
    class PPMd7 < Algorithm
      # PPMd7 parameters. The model mirrors the Rust engine
      # (omnizip-rs `ppmd::ppmd7`), whose values these are.
      module Constants
        # Container magic: distinguishes PPMd7 streams from PPMd8's.
        MAGIC = "PPMD\0".b.freeze

        # Context order range and default.
        MIN_ORDER = 1
        MAX_ORDER = 16
        DEFAULT_ORDER = 6

        # Memory budget in bytes (the node arena is sized from it).
        MIN_MEM_SIZE = 1 << 20 # 1 MB minimum
        MAX_MEM_SIZE = 1 << 30 # 1 GB maximum
        DEFAULT_MEM_SIZE = 1 << 24 # 16 MB default

        # Node arena sizing: the estimate a budget is converted with,
        # and the floor that keeps small inputs working.
        BYTES_PER_NODE = 80
        DEFAULT_MAX_NODES = 1 << 20
        MIN_MAX_NODES = 1 << 10

        # A context rescales (halves its frequencies) at this total.
        RESCALE_THRESHOLD = 1 << 14

        # A child context is only created once its parent has been
        # observed this many times.
        CREATE_MIN_PARENT_OBS = 4

        # Frequency bookkeeping.
        MAX_FREQ_STAT = 0xFFFF
        INIT_ESCAPE_FREQ = 1

        # Symbol alphabet size.
        ALPHABET_SIZE = 256
      end
    end
  end
end
