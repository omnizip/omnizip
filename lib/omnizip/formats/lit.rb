# frozen_string_literal: true

module Omnizip
  module Formats
    module LIT
      autoload :Parser, "omnizip/formats/lit/parser"
      autoload :Decompressor, "omnizip/formats/lit/decompressor"
      autoload :Compressor, "omnizip/formats/lit/compressor"
      autoload :CommandHandler, "omnizip/formats/lit/command_handler"
      autoload :ContentEncoder, "omnizip/formats/lit/content_encoder"
      autoload :ContentTypeDetector, "omnizip/formats/lit/content_type_detector"
      autoload :DirectoryBuilder, "omnizip/formats/lit/directory_builder"
      autoload :GuidGenerator, "omnizip/formats/lit/guid_generator"
      autoload :HeaderWriter, "omnizip/formats/lit/header_writer"
      autoload :PieceBuilder, "omnizip/formats/lit/piece_builder"
      autoload :StructureBuilder, "omnizip/formats/lit/structure_builder"
    end
  end
end
