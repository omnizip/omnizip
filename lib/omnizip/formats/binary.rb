# frozen_string_literal: true

module Omnizip
  module Formats
    module Binary
      autoload :Bitstream, "omnizip/formats/binary/bitstream"
      autoload :BitstreamWriter, "omnizip/formats/binary/bitstream_writer"

      autoload :CFHeader, "omnizip/formats/binary/structures"
      autoload :CFFolder, "omnizip/formats/binary/structures"
      autoload :CFFile, "omnizip/formats/binary/structures"
      autoload :CFData, "omnizip/formats/binary/structures"

      autoload :CHMITSFHeader, "omnizip/formats/binary/chm_structures"
      autoload :CHMHeaderSectionTable, "omnizip/formats/binary/chm_structures"
      autoload :CHMHeaderSection0, "omnizip/formats/binary/chm_structures"
      autoload :CHMHeaderSection1, "omnizip/formats/binary/chm_structures"
      autoload :PMGLChunkHeader, "omnizip/formats/binary/chm_structures"
      autoload :PMGIChunkHeader, "omnizip/formats/binary/chm_structures"
      autoload :CHMLZXControlData, "omnizip/formats/binary/chm_structures"
      autoload :LZXResetTableHeader, "omnizip/formats/binary/chm_structures"
      autoload :ENCINTReader, "omnizip/formats/binary/chm_structures"
      autoload :ENCINTWriter, "omnizip/formats/binary/chm_structures"

      autoload :SZDDStructures, "omnizip/formats/binary/szdd_structures"
      autoload :KWAJStructures, "omnizip/formats/binary/kwaj_structures"
      autoload :HLPStructures, "omnizip/formats/binary/hlp_structures"
      autoload :LITStructures, "omnizip/formats/binary/lit_structures"
      autoload :OABStructures, "omnizip/formats/binary/oab_structures"
      autoload :InstallShieldStructures, "omnizip/formats/binary/installshield_structures"
    end
  end
end
