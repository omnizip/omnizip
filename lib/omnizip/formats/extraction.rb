# frozen_string_literal: true

module Omnizip
  module Formats
    # Internal format-layer extraction worker pool used by
    # Omnizip::Formats helpers. This is distinct from the public recursive
    # extraction feature Omnizip::Extraction (lib/omnizip/extraction/):
    # callers who want recursive archive extraction should use
    # Omnizip::Extraction::Archive, not this internal helper.
    module Extraction
      autoload :FileOperations, "omnizip/formats/extraction/file_operations"
      autoload :BaseExtractor, "omnizip/formats/extraction/base_extractor"
      autoload :Extractor, "omnizip/formats/extraction/extractor"
      autoload :FileExtractionWork, "omnizip/formats/extraction/file_extraction_work"
      autoload :FileExtractionWorker, "omnizip/formats/extraction/file_extraction_worker"
    end
  end
end
