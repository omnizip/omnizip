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
      # Stream facade over Codec.decompress: reads one container from
      # +input+ and returns the plaintext. The context order comes from
      # the container; +mem_size+ must be at least the encoder's budget.
      class Decoder
        attr_reader :mem_size

        # @param input [IO] holds the container bytes
        # @param options [Hash] :mem_size
        def initialize(input, options = {})
          @input = input
          @mem_size = options[:mem_size] || Model::DEFAULT_MEM_SIZE
        end

        # @return [String] the decompressed bytes (binary encoded)
        def decode_stream
          Codec.decompress(@input.read, nil, @mem_size)
        end
      end
    end
  end
end
