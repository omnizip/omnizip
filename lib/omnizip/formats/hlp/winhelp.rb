# frozen_string_literal: true

module Omnizip
  module Formats
    module HLP
      module WinHelp
        autoload :Parser, "omnizip/formats/hlp/winhelp/parser"
        autoload :Decompressor, "omnizip/formats/hlp/winhelp/decompressor"
        autoload :Compressor, "omnizip/formats/hlp/winhelp/compressor"
        autoload :BTreeBuilder, "omnizip/formats/hlp/winhelp/btree_builder"
        autoload :ZeckLZ77, "omnizip/formats/hlp/winhelp/zeck_lz77"
      end
    end
  end
end
