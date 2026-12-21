# frozen_string_literal: true

module Omnizip
  module Formats
    module OAB
      autoload :Decompressor, "omnizip/formats/oab/decompressor"
      autoload :Compressor, "omnizip/formats/oab/compressor"
      autoload :CommandHandler, "omnizip/formats/oab/command_handler"
    end
  end
end
