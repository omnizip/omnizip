# frozen_string_literal: true

require "omnizip"

module Omnizip
  module Extraction
    module Extractors
      class ZipExtractor < Extractor
        handles :zip

        def extract(target)
          reader = Omnizip::Formats::Zip::Reader.new(@archive)
          reader.read
          reader.extract_all(target)
        end
      end
    end
  end
end
