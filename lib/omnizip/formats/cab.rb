# frozen_string_literal: true

module Omnizip
  module Formats
    module CAB
      autoload :Parser, "omnizip/formats/cab/parser"
      autoload :Decompressor, "omnizip/formats/cab/decompressor"
      autoload :Extractor, "omnizip/formats/cab/extractor"
      autoload :Compressor, "omnizip/formats/cab/compressor"
      autoload :CommandHandler, "omnizip/formats/cab/command_handler"
      autoload :FileCompressionWork, "omnizip/formats/cab/file_compression_work"
      autoload :FileCompressionWorker, "omnizip/formats/cab/file_compression_worker"
      autoload :NativeBridge, "omnizip/formats/cab/native_bridge"
    end
  end
end
