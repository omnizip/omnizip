# frozen_string_literal: true

module Omnizip
  module Formats
    module Huffman
      autoload :Tree, "omnizip/formats/huffman/tree"
      autoload :Decoder, "omnizip/formats/huffman/decoder"
      autoload :Encoder, "omnizip/formats/huffman/encoder"
    end
  end
end
