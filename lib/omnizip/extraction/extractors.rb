# frozen_string_literal: true

module Omnizip
  module Extraction
    module Extractors
      autoload :Extractor, "omnizip/extraction/extractors/extractor"
      autoload :CabExtractor, "omnizip/extraction/extractors/cab_extractor"
      autoload :CpioExtractor, "omnizip/extraction/extractors/cpio_extractor"
      autoload :GzipExtractor, "omnizip/extraction/extractors/gzip_extractor"
      autoload :OleExtractor, "omnizip/extraction/extractors/ole_extractor"
      autoload :RpmExtractor, "omnizip/extraction/extractors/rpm_extractor"
      autoload :SevenZipExtractor, "omnizip/extraction/extractors/seven_zip_extractor"
      autoload :TarExtractor, "omnizip/extraction/extractors/tar_extractor"
      autoload :XarExtractor, "omnizip/extraction/extractors/xar_extractor"
      autoload :XzExtractor, "omnizip/extraction/extractors/xz_extractor"
      autoload :ZipExtractor, "omnizip/extraction/extractors/zip_extractor"
      autoload :NativeExtractor, "omnizip/extraction/extractors/native_extractor"
    end
  end
end
