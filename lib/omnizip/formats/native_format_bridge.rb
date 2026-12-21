# frozen_string_literal: true

module Omnizip
  module Formats
    # Builds the Ruby model graph from the Rust native extension
    # (Omnizip::Formats::Native) for every non-CAB format, mirroring the CAB
    # NativeBridge. Extraction fast paths read the native objects attached
    # to these models.
    module NativeFormatBridge
      module_function

      # Parse an InstallShield header file through the native engine.
      #
      # @param filename [String] Path to data1.hdr
      # @return [Models::InstallShieldCabinet]
      def installshield_cabinet_for(filename)
        native = Native::InstallShield.open(filename)
        build_installshield(native, filename)
      end

      # Parse InstallShield header bytes through the native engine.
      #
      # @param data [String] Header bytes
      # @param filename [String, nil] Path for reference
      # @return [Models::InstallShieldCabinet]
      def installshield_cabinet_from_bytes(data, filename = nil)
        native = Native::InstallShield.parse(data)
        build_installshield(native, filename)
      end

      def build_installshield(native, filename)
        cabinet = Models::InstallShieldCabinet.new(filename)
        cabinet.version = native.version
        cabinet.major_version = native.major_version
        cabinet.volume_info = native.volume_info
        cabinet.cab_descriptor_offset = native.cab_descriptor_offset
        cabinet.cab_descriptor_size = native.cab_descriptor_size
        cabinet.raw_file_count = native.raw_file_count
        cabinet.directories = native.directories
        groups = native.component_file_groups
        cabinet.components = native.components.each_with_index.map do |name, index|
          Models::InstallShieldComponent.new(name, groups[index] || [])
        end
        cabinet.file_groups = native.file_groups.map do |info|
          Models::InstallShieldFileGroup.new(
            info["name"], info["first_file"], info["last_file"]
          )
        end
        cabinet.files = native.files.map do |info|
          file = Models::InstallShieldFile.new(info["index"])
          file.name = info["name"]
          file.filename = info["filename"]
          file.directory = info["directory"]
          file.directory_index = info["directory_index"]
          file.name_offset = info["name_offset"]
          file.flags = info["flags"]
          file.expanded_size = info["expanded_size"]
          file.compressed_size = info["compressed_size"]
          file.data_offset = info["data_offset"]
          file.md5 = info["md5"]
          file.volume = info["volume"]
          file.link_previous = info["link_previous"]
          file.link_next = info["link_next"]
          file.link_flags = info["link_flags"]
          file
        end
        cabinet.native_cabinet = native
        cabinet
      end

      # Parse an HLP (QuickHelp or WinHelp) file through the native engine.
      #
      # @param filename [String] Path to the HLP file
      # @return [Models::HLPHeader, Models::WinHelpHeader]
      def hlp_header(filename)
        native = Native::Hlp.parse(::File.binread(filename))
        info = native.quickhelp_info
        if info
          header = Models::HLPHeader.new(
            version: info["version"],
            attributes: info["attributes"],
            control_character: info["control_character"],
            topic_count: info["topic_count"],
            context_count: info["context_count"],
            display_width: info["display_width"],
            predefined_ctx_count: info["predefined_ctx_count"],
            database_name: info["database_name"],
            topic_index_offset: info["topic_index_offset"],
            context_strings_offset: info["context_strings_offset"],
            context_map_offset: info["context_map_offset"],
            keywords_offset: info["keywords_offset"],
            huffman_tree_offset: info["huffman_tree_offset"],
            topic_text_offset: info["topic_text_offset"],
            database_size: info["database_size"],
            filename: filename,
          )
          header.topics = info["topics"].map do |topic|
            Models::HLPTopic.new(
              index: topic["index"], offset: topic["offset"], size: topic["size"],
            )
          end
          header.contexts = info["contexts"]
          header.context_map = info["context_map"]
          header.keywords = info["keywords"]
          tree = info["huffman_tree"]
          header.huffman_tree = tree unless tree.nil? || tree.empty?
          header.native_hlp = native
          return header
        end

        info = native.winhelp_info
        header = Models::WinHelpHeader.new(
          version: info["version"].to_sym,
          magic: info["magic"],
          directory_offset: info["directory_offset"],
          free_list_offset: info["free_list_offset"],
          file_size: info["file_size"],
          filename: filename,
        )
        header.internal_files = info["files"].map do |file|
          entry = { filename: file["name"], file_size: file["size"] }
          entry[:starting_block] = file["starting_block"] unless file["starting_block"].nil?
          entry[:file_offset] = file["file_offset"] unless file["file_offset"].nil?
          entry
        end
        header.native_hlp = native
        header
      end

      # Parse a LIT file through the native engine.
      #
      # @param filename [String] Path to the LIT file
      # @return [Models::LITFile]
      def lit_file(filename)
        native = Native::Lit.parse(::File.binread(filename))
        lit = Models::LITFile.new
        lit.filename = filename
        lit.version = native.version
        lit.header_guid = native.header_guid
        lit.content_offset = native.content_offset
        lit.drm_level = native.drm_level
        lit.language_id = 0x409
        lit.creator_id = 0
        lit.timestamp = 0

        directory = Models::LITDirectory.new
        raw_entries = native.directory_entries || []
        directory.entries = raw_entries.map do |info|
          entry = Models::LITDirectoryEntry.new
          entry.name = info["name"]
          entry.section = info["section"]
          entry.offset = info["offset"]
          entry.size = info["size"]
          entry.bytes_read = 0
          entry
        end
        directory.num_chunks = native.directory_num_chunks
        directory.entry_chunklen = native.directory_chunk_size
        lit.directory = directory

        native.sections.each do |info|
          section = Models::LITSection.new
          section.name = info["name"]
          section.transforms = info["transforms"] || []
          section.compressed = info["compressed"]
          section.encrypted = info["encrypted"]
          section.window_size = info["window_size"] || 0
          section.uncompressed_length = info["uncompressed_length"]
          section.compressed_length = info["compressed_length"]
          section.reset_interval = info["reset_interval"]
          section.reset_table = info["reset_table"] || []
          lit.sections[info["id"]] = section
        end

        mappings = native.manifest.map do |info|
          mapping = Models::LITManifestMapping.new
          mapping.internal_name = info["internal_name"]
          mapping.original_name = info["original_name"]
          mapping.content_type = info["content_type"]
          mapping.offset = 0
          mapping.group = 0
          mapping.bytes_read = 0
          mapping
        end
        unless mappings.empty?
          manifest = Models::LITManifest.new
          manifest.mappings = mappings
          lit.manifest = manifest
        end
        lit.native_lit = native
        lit
      end

      # Parse a CHM file through the native engine.
      #
      # @param filename [String] Path to the CHM file
      # @return [Models::CHMHeader]
      def chm_header(filename)
        native = Native::Chm.parse(::File.binread(filename))
        header = Models::CHMHeader.new
        header.filename = filename
        header.version = native.version
        header.timestamp = native.timestamp
        header.language = native.language
        header.length = native.length
        header.dir_offset = native.dir_offset
        header.chunk_size = native.chunk_size
        header.density = native.density
        header.depth = native.depth
        header.index_root = native.index_root
        header.first_pmgl = native.first_pmgl
        header.last_pmgl = native.last_pmgl
        header.num_chunks = native.num_chunks
        header.sec0.offset = native.sec0_offset
        header.files = build_chm_chain(header, native.files, reverse: false)
        header.sysfiles = build_chm_chain(header, native.system_files, reverse: true)
        header.native_chm = native
        header
      end

      def build_chm_chain(header, entries, reverse:)
        entries = entries.reverse if reverse
        head = nil
        previous = nil
        entries.each do |info|
          file = Models::CHMFile.new
          file.filename = info["name"]
          file.offset = info["offset"]
          file.length = info["size"]
          file.section = info["section"].zero? ? header.sec0 : header.sec1
          if previous
            previous.next_file = file
          else
            head = file
          end
          previous = file
        end
        head
      end
    end
  end
end
