# frozen_string_literal: true

module Omnizip
  module Formats
    module SZDD
      autoload :Parser, "omnizip/formats/szdd/parser"
      autoload :Decompressor, "omnizip/formats/szdd/decompressor"
      autoload :Compressor, "omnizip/formats/szdd/compressor"
      autoload :CommandHandler, "omnizip/formats/szdd/command_handler"
    end
  end
end
