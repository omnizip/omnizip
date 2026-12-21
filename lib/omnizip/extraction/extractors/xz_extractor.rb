# frozen_string_literal: true

require "omnizip"

module Omnizip
  module Extraction
    module Extractors
      class XzExtractor < Extractor
        handles :xz

        def extract(target)
          data = Omnizip::Formats::Xz.decompress(@archive)
          extract_inner(data, target)
        end
      end
    end
  end
end
