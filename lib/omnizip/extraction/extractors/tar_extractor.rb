# frozen_string_literal: true

require "omnizip"

module Omnizip
  module Extraction
    module Extractors
      class TarExtractor < Extractor
        handles :tar

        def extract(target)
          reader = Omnizip::Formats::Tar::Reader.open(@archive)
          reader.extract_all(target)
        end
      end
    end
  end
end
