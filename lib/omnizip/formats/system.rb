# frozen_string_literal: true

module Omnizip
  module Formats
    module System
      autoload :IOSystem, "omnizip/formats/system/io_system"
      autoload :FileHandle, "omnizip/formats/system/file_handle"
      autoload :MemoryHandle, "omnizip/formats/system/memory_handle"
    end
  end
end
