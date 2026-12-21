# frozen_string_literal: true

module Omnizip
  module Formats
    module Decompressors
      autoload :Base, "omnizip/formats/decompressors/base"
      autoload :None, "omnizip/formats/decompressors/none"
      autoload :LZSS, "omnizip/formats/decompressors/lzss"
      autoload :MSZIP, "omnizip/formats/decompressors/mszip"
      autoload :LZX, "omnizip/formats/decompressors/lzx"
      autoload :Quantum, "omnizip/formats/decompressors/quantum"
    end
  end
end
