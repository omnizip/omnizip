# frozen_string_literal: true

require "zlib"

module Omnizip
  module Extraction
    module Extractors
      class GzipExtractor < Extractor
        handles :gzip

        def extract(target)
          data = Zlib::GzipReader.open(@archive, &:read)
          extract_inner(data, target)
        end
      end
    end
  end
end
