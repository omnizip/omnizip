# frozen_string_literal: true

module Omnizip
  module Formats
    module CHM
      autoload :Parser, "omnizip/formats/chm/parser"
      autoload :Decompressor, "omnizip/formats/chm/decompressor"
      autoload :Compressor, "omnizip/formats/chm/compressor"
      autoload :CommandHandler, "omnizip/formats/chm/command_handler"
    end
  end
end
