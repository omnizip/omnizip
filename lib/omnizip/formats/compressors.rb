# frozen_string_literal: true

module Omnizip
  module Formats
    module Compressors
      autoload :Base, "omnizip/formats/compressors/base"
      autoload :LZSS, "omnizip/formats/compressors/lzss"
      autoload :MSZIP, "omnizip/formats/compressors/mszip"
      autoload :LZX, "omnizip/formats/compressors/lzx"
      autoload :Quantum, "omnizip/formats/compressors/quantum"
    end
  end
end
