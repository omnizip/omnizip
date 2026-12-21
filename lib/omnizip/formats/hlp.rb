# frozen_string_literal: true

module Omnizip
  module Formats
    module HLP
      autoload :Parser, "omnizip/formats/hlp/parser"
      autoload :Decompressor, "omnizip/formats/hlp/decompressor"
      autoload :Compressor, "omnizip/formats/hlp/compressor"
      autoload :CommandHandler, "omnizip/formats/hlp/command_handler"
      autoload :WinHelp, "omnizip/formats/hlp/winhelp"
      autoload :QuickHelp, "omnizip/formats/hlp/quickhelp"
    end
  end
end
