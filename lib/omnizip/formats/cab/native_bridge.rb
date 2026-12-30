# frozen_string_literal: true

module Omnizip
  module Formats
    module CAB
      # Builds the Ruby Models::Cabinet graph from the Rust engine's
      # listing (Omnizip::Formats::Native::Cabinet). The models keep every
      # downstream consumer working — extraction reads content through
      # the engine via the native fast path, list/CLI/validator code
      # sees the same attribute surface the BinData parser produces.
      module NativeBridge
        module_function

        # Parse a cabinet file through the Rust engine.
        #
        # @param filename [String] Path to the CAB file
        # @return [Models::Cabinet]
        def cabinet_for(filename)
          bytes = ::File.binread(filename)
          native = ::Omnizip::Formats::Native.parse(bytes)
          build_models(native, filename, bytes)
        rescue ::SystemCallError => e
          # The Ruby parser surfaces unopenable files as Omnizip::Formats::IOError
          # (System::FileHandle); keep that contract on the native tier.
          raise IOError, "Cannot open file #{filename}: #{e.message}"
        rescue ::RuntimeError => e
          raise ParseError, ruby_parser_message(e.message)
        end

        # The CLI and specs assert the Ruby parser's canonical messages;
        # map the engine's wording for the common cases (anything else
        # passes through unchanged).
        PARSE_MESSAGES = {
          /unexpected end of data while reading CFHEADER/i => "Cannot read CAB header",
          /invalid signature/i => "Invalid CAB signature",
          /invalid CFHEADER folder count: 0x0/i => "No folders in cabinet",
          /invalid CFHEADER file count: 0x0/i => "No files in cabinet",
        }.freeze

        def ruby_parser_message(message)
          PARSE_MESSAGES.each do |pattern, canonical|
            return canonical if message.match?(pattern)
          end
          message
        end

        # Bridge an already-parsed native cabinet (the search flow).
        #
        # @param native [Omnizip::Formats::Native::Cabinet]
        # @param filename [String]
        # @param bytes [String] the raw bytes the native cabinet parsed
        # @return [Models::Cabinet]
        def build_models(native, filename, bytes)
          cabinet = Models::Cabinet.new(filename)
          cabinet.length = native.cabinet_size
          cabinet.set_id = native.set_id
          cabinet.set_index = native.cabinet_index
          # The engine does not link prev/next cabinets, but the header
          # flag bits themselves (reserve-present, prev/next) are read
          # verbatim so has_reserve?/has_prev?/has_next? behave as the
          # BinData parser's would.
          cabinet.flags = native.flags
          cabinet.set_blocks_info(0, native.data_resv)
          assign_cabinet_names(cabinet, bytes)
          raise ParseError, "No folders in cabinet" if native.folders.empty?
          raise ParseError, "No files in cabinet" if native.files.empty?

          native.folders.each do |folder|
            model = Models::Folder.new(cabinet, folder["data_start"])
            model.comp_type = folder["type_compress"]
            model.num_blocks = folder["blocks"]
            cabinet.folders << model
          end

          native.files.each_with_index do |file, index|
            # The Ruby parser rejects zero-length names at parse time
            # ("Cannot read string"); keep that contract on the native
            # tier until the engine itself rejects them.
            raise ParseError, "Cannot read string" if file["name"].empty?

            model = Models::File.new
            model.filename = file["name"]
            model.length = file["size"]
            model.offset = file["offset"]
            model.folder_index = file["folder_index"]
            model.folder = cabinet.folders[file["folder"]] if
              file["folder"] < cabinet.folders.length
            model.attribs = file["attribs"]
            assign_datetime(model, file["date"], file["time"])
            model.native_index = index
            cabinet.files << model
          end

          # Content lookups go straight back into the engine; the bytes
          # stay for byte-level consumers (checksum validators, salvage).
          cabinet.native_cabinet = native
          cabinet.native_bytes = bytes
          cabinet
        end

        # Read the prev/next cabinet names from the raw header bytes. The
        # engine keeps only the flag bits, but the BinData parser exposes
        # the names (and the multi-part contracts read them).
        def assign_cabinet_names(cabinet, bytes)
          offset = Constants::CFHEADER_SIZE
          flags = cabinet.flags
          if flags.anybits?(Constants::FLAG_RESERVE_PRESENT)
            return if bytes.bytesize < offset + Constants::CFHEADER_EXT_SIZE

            header_resv = bytes.byteslice(offset, 2).unpack1("v")
            offset += Constants::CFHEADER_EXT_SIZE + header_resv
          end
          if flags.anybits?(Constants::FLAG_PREV_CABINET)
            cabinet.prevname, offset = read_cab_string(bytes, offset)
            _previnfo, offset = read_cab_string(bytes, offset, permit_empty: true)
          end
          return unless flags.anybits?(Constants::FLAG_NEXT_CABINET)

          cabinet.nextname, = read_cab_string(bytes, offset)
        end

        # Read a NUL-terminated header string (the Ruby parser's
        # `read_string` contract) starting at `offset`.
        def read_cab_string(bytes, offset, permit_empty: false)
          slice = bytes.byteslice(offset, 256)
          raise ParseError, "Cannot read string" if slice.nil? || slice.empty?

          null_pos = slice.index("\x00")
          raise ParseError, "String not null-terminated" if null_pos.nil?

          if null_pos.zero? && !permit_empty
            raise ParseError, "Empty string not permitted"
          end

          [slice.byteslice(0, null_pos), offset + null_pos + 1]
        end

        # Decode the DOS date/time words (the Ruby parser's math).
        def assign_datetime(model, date_word, time_word)
          model.date_d = date_word & 0x1F
          model.date_m = (date_word >> 5) & 0x0F
          model.date_y = 1980 + ((date_word >> 9) & 0x7F)
          model.time_h = (time_word >> 11) & 0x1F
          model.time_m = (time_word >> 5) & 0x3F
          model.time_s = (time_word & 0x1F) * 2
        end
      end
    end
  end
end
