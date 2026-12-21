# frozen_string_literal: true

module Omnizip
  module Formats
    module Extraction
      autoload :FileOperations, "omnizip/formats/extraction/file_operations"
      autoload :BaseExtractor, "omnizip/formats/extraction/base_extractor"
      autoload :Extractor, "omnizip/formats/extraction/extractor"
      autoload :FileExtractionWork, "omnizip/formats/extraction/file_extraction_work"
      autoload :FileExtractionWorker, "omnizip/formats/extraction/file_extraction_worker"
    end
  end
end
