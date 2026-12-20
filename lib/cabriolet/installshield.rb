# frozen_string_literal: true

module Cabriolet
  # InstallShield 5+ (InstallScript) cabinet support
  module InstallShield
    autoload :Compression, "cabriolet/installshield/compression"
    autoload :Parser, "cabriolet/installshield/parser"
    autoload :VolumeReader, "cabriolet/installshield/volume_reader"
    autoload :ChunkedStream, "cabriolet/installshield/chunked_stream"
    autoload :Decompressor, "cabriolet/installshield/decompressor"
    autoload :CommandHandler, "cabriolet/installshield/command_handler"
  end
end
