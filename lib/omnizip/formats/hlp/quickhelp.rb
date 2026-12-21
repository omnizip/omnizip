# frozen_string_literal: true

module Omnizip
  module Formats
    module HLP
      module QuickHelp
        autoload :Parser, "omnizip/formats/hlp/quickhelp/parser"
        autoload :Decompressor, "omnizip/formats/hlp/quickhelp/decompressor"
        autoload :Compressor, "omnizip/formats/hlp/quickhelp/compressor"
        autoload :CompressionStream, "omnizip/formats/hlp/quickhelp/compression_stream"
        autoload :FileWriter, "omnizip/formats/hlp/quickhelp/file_writer"
        autoload :HuffmanStream, "omnizip/formats/hlp/quickhelp/huffman_stream"
        autoload :HuffmanTree, "omnizip/formats/hlp/quickhelp/huffman_tree"
        autoload :OffsetCalculator, "omnizip/formats/hlp/quickhelp/offset_calculator"
        autoload :StructureBuilder, "omnizip/formats/hlp/quickhelp/structure_builder"
        autoload :TopicBuilder, "omnizip/formats/hlp/quickhelp/topic_builder"
        autoload :TopicCompressor, "omnizip/formats/hlp/quickhelp/topic_compressor"
      end
    end
  end
end
