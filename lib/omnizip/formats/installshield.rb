# frozen_string_literal: true

module Omnizip
  module Formats
    # InstallShield 5+ (InstallScript) cabinet support
    module InstallShield
      autoload :Compression, "omnizip/formats/installshield/compression"
      autoload :Parser, "omnizip/formats/installshield/parser"
      autoload :VolumeReader, "omnizip/formats/installshield/volume_reader"
      autoload :ChunkedStream, "omnizip/formats/installshield/chunked_stream"
      autoload :Decompressor, "omnizip/formats/installshield/decompressor"
      autoload :CommandHandler, "omnizip/formats/installshield/command_handler"
    end
  end
end
