# frozen_string_literal: true

module Omnizip
  module Formats
    module KWAJ
      autoload :Parser, "omnizip/formats/kwaj/parser"
      autoload :Decompressor, "omnizip/formats/kwaj/decompressor"
      autoload :Compressor, "omnizip/formats/kwaj/compressor"
      autoload :CommandHandler, "omnizip/formats/kwaj/command_handler"
    end
  end
end
