# frozen_string_literal: true

module Omnizip
  module Formats
    module Zip
      # An entry name is UTF-8 only when the entry's general-purpose flag
      # (bit 11) says so. Without the flag the name is in the writer's code
      # page — CP932 for the Japanese vendor archives that fail extraction —
      # and forcing UTF-8 on those bytes yields a string the filesystem
      # refuses with Errno::EILSEQ (fontist/fontist#379).
      module Filename
        # Legacy code page assumed for an unflagged name that is not valid
        # UTF-8. ASCII names decode identically under every code page.
        FALLBACK_ENCODING = Encoding::CP932

        module_function

        def decode(bytes, flags)
          if (flags & Constants::FLAG_UTF8).positive?
            return bytes.dup.force_encoding(Encoding::UTF_8).scrub
          end

          utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
          return utf8 if utf8.valid_encoding?

          fallback = bytes.dup.force_encoding(FALLBACK_ENCODING)
          return fallback.encode(Encoding::UTF_8) if fallback.valid_encoding?

          utf8.scrub
        end
      end
    end
  end
end
