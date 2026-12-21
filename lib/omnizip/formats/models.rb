# frozen_string_literal: true

module Omnizip
  module Formats
    module Models
      autoload :Cabinet, "omnizip/formats/models/cabinet"
      autoload :Folder, "omnizip/formats/models/folder"
      autoload :FolderData, "omnizip/formats/models/folder_data"
      autoload :File, "omnizip/formats/models/file"

      autoload :CHMHeader, "omnizip/formats/models/chm_header"
      autoload :CHMSection, "omnizip/formats/models/chm_section"
      autoload :CHMSecUncompressed, "omnizip/formats/models/chm_section"
      autoload :CHMSecMSCompressed, "omnizip/formats/models/chm_section"
      autoload :CHMFile, "omnizip/formats/models/chm_file"

      autoload :SZDDHeader, "omnizip/formats/models/szdd_header"
      autoload :KWAJHeader, "omnizip/formats/models/kwaj_header"

      autoload :HLPHeader, "omnizip/formats/models/hlp_header"
      autoload :HLPTopic, "omnizip/formats/models/hlp_file"
      autoload :HLPFile, "omnizip/formats/models/hlp_file"
      autoload :HLPLine, "omnizip/formats/models/hlp_file"
      autoload :TextAttribute, "omnizip/formats/models/hlp_file"

      autoload :WinHelpHeader, "omnizip/formats/models/winhelp_header"

      autoload :LITFile, "omnizip/formats/models/lit_header"
      autoload :LITSection, "omnizip/formats/models/lit_header"
      autoload :LITDirectory, "omnizip/formats/models/lit_header"
      autoload :LITDirectoryEntry, "omnizip/formats/models/lit_header"
      autoload :LITManifest, "omnizip/formats/models/lit_header"
      autoload :LITManifestMapping, "omnizip/formats/models/lit_header"

      autoload :OABHeader, "omnizip/formats/models/oab_header"
      autoload :OABBlockHeader, "omnizip/formats/models/oab_header"
      autoload :OABPatchBlockHeader, "omnizip/formats/models/oab_header"

      autoload :InstallShieldCabinet, "omnizip/formats/models/installshield"
      autoload :InstallShieldComponent, "omnizip/formats/models/installshield"
      autoload :InstallShieldFileGroup, "omnizip/formats/models/installshield"
      autoload :InstallShieldFile, "omnizip/formats/models/installshield"
    end
  end
end
