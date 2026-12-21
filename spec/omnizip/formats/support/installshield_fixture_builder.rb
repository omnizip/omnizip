# frozen_string_literal: true

require "digest"
require "omnizip/formats"

# Builds minimal synthetic InstallShield 5+ cabinet sets for the specs.
#
# All fixed records are serialized with the same BinData classes the parser
# reads. The builder lays out a header file (data1.hdr) plus one or more
# volumes (data1.cab, data2.cab, ...), including split files.
module InstallShieldFixtureBuilder
  DEFAULT_DESCRIPTOR_OFFSET = 0x100
  V5_DESCRIPTOR_SIZE = 0x3A
  V6_DESCRIPTOR_SIZE = 0x57
  MSZIP_FRAME_SIZE = 32_768
  LZX_CHUNK_SIZE = 60_000
  STORED_NAMES = %i[stored none store].freeze

  # Internal description of one file after compression
  BuiltFile = Struct.new(
    :index, :spec, :data, :payload, :parts, :flags, :volume, :data_offset,
    keyword_init: true
  )

  # One volume entry (a file or one part of a split file)
  VolumeEntry = Struct.new(:file, :part, :offset, keyword_init: true)

  # Build a cabinet set
  class Builder
    # Initialize a builder
    #
    # @param version [Integer] Header major version (5..19)
    # @param directories [Array<String>] Directory names
    # @param files [Array<Hash>] File specifications
    # @param components [Array<Hash>] Component specifications
    # @param file_groups [Array<Hash>] File group specifications
    def initialize(version:, directories:, files:, components: [], file_groups: [])
      @version = version
      @directories = directories
      @file_specs = files
      @component_specs = components
      @file_group_specs = file_groups
      @built_files = []
      @volume_entries = Hash.new { |hash, key| hash[key] = [] }
    end

    # Write the cabinet set into a directory
    #
    # @param dir [String] Destination directory
    # @return [String] Path to data1.hdr
    def write(dir)
      prepare_files
      layout_volumes

      header = build_header
      header_path = File.join(dir, "data1.hdr")
      File.binwrite(header_path, header)

      write_volumes(dir)
      header_path
    end

    private

    def prepare_files
      @file_specs.each_with_index do |spec, index|
        data = spec[:data].to_s.b
        payload = build_payload(data, spec[:compression] || :stored)
        payload = obfuscate_payload(payload) if spec[:obfuscated]

        parts = split_payload(payload, spec[:split])
        flags = 0
        flags |= Omnizip::Formats::Constants::INSTALLSHIELD_FILE_COMPRESSED unless STORED_NAMES.include?(spec[:compression] || :stored)
        flags |= Omnizip::Formats::Constants::INSTALLSHIELD_FILE_SPLIT if parts.size > 1 && @version > 5
        flags |= Omnizip::Formats::Constants::INSTALLSHIELD_FILE_OBFUSCATED if spec[:obfuscated]

        @built_files << BuiltFile.new(
          index: index,
          spec: spec,
          data: data,
          payload: payload,
          parts: parts,
          flags: flags,
          volume: spec[:volume] || 1,
          data_offset: 0,
        )
      end
    end

    def build_payload(data, compression)
      case compression
      when :mszip then compress_mszip(data)
      when :lzx then compress_lzx(data)
      else data.dup
      end
    end

    # Compress data into InstallShield's length-prefixed DEFLATE chunks
    def compress_mszip(data)
      io = Omnizip::Formats::System::IOSystem.new
      framed = String.new(encoding: Encoding::BINARY)
      position = 0

      while position < data.bytesize
        slice = data.byteslice(position, MSZIP_FRAME_SIZE)
        input = Omnizip::Formats::System::MemoryHandle.new(slice)
        output = Omnizip::Formats::System::MemoryHandle.new("", Omnizip::Formats::Constants::MODE_WRITE)
        Omnizip::Formats::Compressors::MSZIP.new(io, input, output, 65_536).compress

        raw = output.data.byteslice(2, output.data.bytesize - 2)
        framed << [raw.bytesize].pack("v") << raw
        position += slice.bytesize
      end

      framed
    end

    # Compress data with LZX and frame it into length-prefixed chunks
    def compress_lzx(data)
      io = Omnizip::Formats::System::IOSystem.new
      input = Omnizip::Formats::System::MemoryHandle.new(data)
      output = Omnizip::Formats::System::MemoryHandle.new("", Omnizip::Formats::Constants::MODE_WRITE)
      Omnizip::Formats::Compressors::LZX.new(io, input, output, 65_536, window_bits: 15).compress

      framed = String.new(encoding: Encoding::BINARY)
      position = 0

      while position < output.data.bytesize
        slice = output.data.byteslice(position, LZX_CHUNK_SIZE)
        framed << [slice.bytesize].pack("v") << slice
        position += slice.bytesize
      end

      framed
    end

    # Split a payload into parts (for files spanning volumes)
    def split_payload(payload, requested)
      return [payload] unless requested

      if requested.is_a?(Array)
        parts = requested.map do |size|
          part = payload.byteslice(0, size)
          raise ArgumentError, "Split sizes exceed payload" if part.bytesize != size

          payload = payload.byteslice(size, payload.bytesize)
          part
        end
        raise ArgumentError, "Split sizes do not cover the payload" unless payload.empty?

        return parts
      end

      count = requested.to_i
      raise ArgumentError, "Split count must be at least 2" if count < 2

      return split_framed_payload(payload, count) if framed?(payload)

      split_plain_payload(payload, count)
    end

    # Split a framed payload on chunk boundaries
    def split_framed_payload(payload, count)
      boundaries = framed_boundaries(payload)
      target = payload.bytesize / count
      cuts = Array.new(count - 1) do |i|
        boundaries.min_by { |boundary| (boundary - (target * (i + 1))).abs }
      end

      parts = []
      start = 0
      cuts.each do |cut|
        parts << payload.byteslice(start, cut - start)
        start = cut
      end
      parts << payload.byteslice(start, payload.bytesize)
      parts
    end

    # Split an unframed payload into equal-sized parts
    def split_plain_payload(payload, count)
      size = payload.bytesize / count
      parts = []
      position = 0
      while position < payload.bytesize
        parts << payload.byteslice(position, size)
        position += size
      end
      parts
    end

    def framed?(payload)
      return false if payload.bytesize < 2

      position = 0
      while position + 2 <= payload.bytesize
        length = payload.byteslice(position, 2).unpack1("v")
        position += 2 + length
        return false if position > payload.bytesize
      end
      position == payload.bytesize
    end

    def framed_boundaries(payload)
      boundaries = [0]
      position = 0

      while position < payload.bytesize
        length = payload.byteslice(position, 2).unpack1("v")
        position += 2 + length
        boundaries << position
      end

      boundaries
    end

    # Apply the inverse of the InstallShield deobfuscation transform
    def obfuscate_payload(payload)
      result = payload.dup.force_encoding(Encoding::BINARY)
      seed = 0

      result.bytesize.times do |i|
        value = (result.getbyte(i) + (seed % 0x47)) & 0xFF
        value = ((value << 2) | (value >> 6)) & 0xFF
        result.setbyte(i, value ^ 0xD5)
        seed += 1
      end

      result
    end

    # Assign file parts to volumes and compute their offsets
    def layout_volumes
      @built_files.each do |file|
        file.parts.each_with_index do |part, part_index|
          volume = file.parts.size > 1 ? part_index + 1 : file.volume
          @volume_entries[volume] << VolumeEntry.new(file: file, part: part)
        end
      end

      @volume_entries.keys.sort.each do |volume|
        cursor = volume_header_size
        @volume_entries[volume].each do |entry|
          entry.offset = cursor
          cursor += entry.part.bytesize
        end
      end

      @built_files.each do |file|
        first = @volume_entries[file.parts.size > 1 ? 1 : file.volume].find do |entry|
          entry.file.equal?(file)
        end
        file.data_offset = first.offset
        file.volume = file.parts.size > 1 ? 1 : file.volume
      end
    end

    def volume_header_size
      if @version <= 5
        20 + Omnizip::Formats::Constants::INSTALLSHIELD_VOLUME_HEADER_SIZE_V5
      else
        20 + Omnizip::Formats::Constants::INSTALLSHIELD_VOLUME_HEADER_SIZE_V6
      end
    end

    # Build data1.hdr
    def build_header
      table_size = (@directories.size + @built_files.size) * 4
      descriptor_size = @version <= 5 ? V5_DESCRIPTOR_SIZE : V6_DESCRIPTOR_SIZE
      descriptors_offset = 0x276 + table_size
      strings_offset = descriptors_offset + (@built_files.size * descriptor_size)

      directory_offsets = string_offsets(@directories, strings_offset)
      file_name_start = if @directories.empty?
                          strings_offset
                        else
                          directory_offsets.last + encode_string(@directories.last).bytesize
                        end
      position = file_name_start
      name_offsets = @built_files.map do |file|
        offset = position
        position += encode_string(file.spec[:name]).bytesize
        offset
      end

      @buffer = String.new(encoding: Encoding::BINARY)
      @buffer << ("\0".b * (0x276 + table_size))

      descriptor_offsets = @built_files.map do |file|
        append(build_file_descriptor(file, name_offsets[file.index]))
      end

      @directories.each_with_index do |name, index|
        skip_to(directory_offsets[index])
        append(encode_string(name))
      end

      @built_files.each do |file|
        skip_to(name_offsets[file.index])
        append(encode_string(file.spec[:name]))
      end

      component_node = build_components
      file_group_node = build_file_groups

      write_table(directory_offsets, descriptor_offsets, table_size)
      write_descriptor(table_size, component_node, file_group_node)

      common = Omnizip::Formats::Binary::InstallShieldStructures::CommonHeader.new
      common.signature = Omnizip::Formats::Constants::INSTALLSHIELD_SIGNATURE
      common.version = version_word
      common.volume_info = 0
      common.cab_descriptor_offset = DEFAULT_DESCRIPTOR_OFFSET
      common.cab_descriptor_size = @buffer.bytesize

      header = common.to_binary_s
      header << ("\0".b * (DEFAULT_DESCRIPTOR_OFFSET - header.bytesize))
      header << @buffer
      header
    end

    # Compute string offsets for a list of names
    def string_offsets(names, start)
      offsets = []
      position = start
      names.each do |name|
        offsets << position
        position += encode_string(name).bytesize
      end
      offsets
    end

    def skip_to(offset)
      raise "header layout overrun at #{offset}, buffer is #{@buffer.bytesize}" if offset < @buffer.bytesize

      @buffer << ("\0".b * (offset - @buffer.bytesize)) if offset > @buffer.bytesize
    end

    def append(bytes)
      offset = @buffer.bytesize
      @buffer << bytes
      offset
    end

    # Build a file descriptor record
    def build_file_descriptor(file, name_offset)
      directory_index = file.spec[:directory] || 0
      md5 = file.spec.fetch(:md5, Digest::MD5.digest(file.data))
      expanded_size = file.spec.fetch(:expanded_size, file.data.bytesize)

      if @version <= 5
        record = Omnizip::Formats::Binary::InstallShieldStructures::FileDescriptor5.new
        record.name_offset = name_offset - 0x276
        record.directory_index = directory_index
        record.unknown = 0
        record.flags = file.flags
        record.expanded_size = expanded_size
        record.compressed_size = file.payload.bytesize
        record.unknown2 = "\0".b * 0x14
        record.data_offset = file.data_offset
        record.md5 = md5
      else
        record = Omnizip::Formats::Binary::InstallShieldStructures::FileDescriptor6.new
        record.flags = file.flags
        record.expanded_size = expanded_size
        record.compressed_size = file.payload.bytesize
        record.data_offset = file.data_offset
        record.md5 = md5
        record.unknown = "\0".b * 0x10
        record.name_offset = name_offset - 0x276
        record.directory_index = directory_index
        record.unknown2 = "\0".b * 0x0C
        record.link_previous = file.spec.fetch(:link_previous, 0)
        record.link_next = file.spec.fetch(:link_next, 0)
        record.link_flags = file.spec.fetch(:link_flags, 0)
        record.volume = file.volume
      end

      record.to_binary_s
    end

    # Build component descriptors and their linked list
    def build_components
      first_node = nil
      previous_node = nil

      @component_specs.each do |spec|
        name_offset = append(encode_string(spec[:name]))
        group_offsets = spec[:file_groups].map { |name| append(encode_string(name)) }
        table_offset = append(group_offsets.pack("V*"))

        descriptor_offset = append(component_descriptor(spec, name_offset, table_offset))
        node_offset = append(offset_list_entry(name_offset, descriptor_offset, 0))

        first_node ||= node_offset
        patch_next(previous_node, node_offset) if previous_node
        previous_node = node_offset
      end

      first_node
    end

    def component_descriptor(spec, name_offset, table_offset)
      if @version <= 5
        record = Omnizip::Formats::Binary::InstallShieldStructures::ComponentDescriptor5.new
        record.name_offset = name_offset
        record.unknown = "\0".b * 0x6C
      else
        record = Omnizip::Formats::Binary::InstallShieldStructures::ComponentDescriptor6.new
        record.name_offset = name_offset
        record.unknown = "\0".b * 0x6B
      end
      record.file_group_count = spec[:file_groups].size
      record.file_group_table_offset = table_offset
      record.to_binary_s
    end

    # Build file group descriptors and their linked list
    def build_file_groups
      first_node = nil
      previous_node = nil

      @file_group_specs.each do |spec|
        name_offset = append(encode_string(spec[:name]))
        descriptor_offset = append(file_group_descriptor(spec, name_offset))
        node_offset = append(offset_list_entry(name_offset, descriptor_offset, 0))

        first_node ||= node_offset
        patch_next(previous_node, node_offset) if previous_node
        previous_node = node_offset
      end

      first_node
    end

    def file_group_descriptor(spec, name_offset)
      if @version <= 5
        record = Omnizip::Formats::Binary::InstallShieldStructures::FileGroupDescriptor5.new
        record.name_offset = name_offset
        record.unknown = "\0".b * 0x48
      else
        record = Omnizip::Formats::Binary::InstallShieldStructures::FileGroupDescriptor6.new
        record.name_offset = name_offset
        record.unknown = "\0".b * 0x12
      end
      record.first_file = spec.fetch(:first_file, 0)
      record.last_file = spec.fetch(:last_file, @built_files.size - 1)
      record.to_binary_s
    end

    def offset_list_entry(name_offset, descriptor_offset, next_offset)
      record = Omnizip::Formats::Binary::InstallShieldStructures::OffsetListEntry.new
      record.name_offset = name_offset
      record.descriptor_offset = descriptor_offset
      record.next_offset = next_offset
      record.to_binary_s
    end

    def patch_next(previous_node, node_offset)
      @buffer[previous_node + 8, 4] = [node_offset].pack("V")
    end

    # Patch the directory/file offset table
    def write_table(directory_offsets, descriptor_offsets, table_size)
      entries = directory_offsets.map { |offset| offset - 0x276 }

      if @version <= 5
        descriptor_offsets.each { |offset| entries << (offset - 0x276) }
      else
        @built_files.size.times { entries << 0 }
      end

      @buffer[0x276, table_size] = entries.pack("V*")
    end

    # Patch the fixed cab descriptor
    def write_descriptor(table_size, component_node, file_group_node)
      descriptor = Omnizip::Formats::Binary::InstallShieldStructures::CabDescriptor.new
      descriptor.unknown0 = "\0".b * 0x0C
      descriptor.file_table_offset = 0x276
      descriptor.unknown1 = 0
      descriptor.file_table_size = table_size
      descriptor.file_table_size2 = table_size
      descriptor.directory_count = @directories.size
      descriptor.unknown2 = "\0".b * 0x08
      descriptor.file_count = @built_files.size
      descriptor.file_table_offset2 = @version <= 5 ? 0 : table_size
      descriptor.unknown3 = "\0".b * 0x0E
      descriptor.file_group_offsets = slot_array(file_group_node)
      descriptor.component_offsets = slot_array(component_node)
      @buffer[0, 0x276] = descriptor.to_binary_s
    end

    def slot_array(first_node)
      values = Array.new(Omnizip::Formats::Constants::INSTALLSHIELD_MAX_COMPONENT_COUNT, 0)
      values[0] = first_node if first_node
      values
    end

    # Write all volume files
    def write_volumes(dir)
      @volume_entries.keys.sort.each do |volume|
        write_volume(dir, volume)
      end
    end

    def write_volume(dir, volume)
      entries = @volume_entries[volume]
      first = entries.first
      last = entries.last
      indices = entries.map { |entry| entry.file.index }

      header = if @version <= 5
                 volume_header_v5(first, last, indices)
               else
                 volume_header_v6(first, last, indices)
               end

      common = Omnizip::Formats::Binary::InstallShieldStructures::CommonHeader.new
      common.signature = Omnizip::Formats::Constants::INSTALLSHIELD_SIGNATURE
      common.version = version_word
      common.volume_info = 0
      common.cab_descriptor_offset = 0
      common.cab_descriptor_size = 0

      data = common.to_binary_s + header
      entries.each do |entry|
        data << ("\0".b * (entry.offset - data.bytesize)) if entry.offset > data.bytesize
        data << entry.part
      end

      File.binwrite(File.join(dir, "data#{volume}.cab"), data)
    end

    def volume_header_v5(first, last, indices)
      record = Omnizip::Formats::Binary::InstallShieldStructures::VolumeHeader5.new
      record.data_offset = volume_header_size
      record.unknown = 0
      record.first_file_index = indices.min
      record.last_file_index = indices.max
      record.first_file_offset = first.offset
      record.first_file_size_expanded = part_size(first)
      record.first_file_size_compressed = part_size(first)
      record.last_file_offset = last.offset
      record.last_file_size_expanded = part_size(last)
      record.last_file_size_compressed = part_size(last)
      record.to_binary_s
    end

    def volume_header_v6(first, last, indices)
      record = Omnizip::Formats::Binary::InstallShieldStructures::VolumeHeader6.new
      record.data_offset = volume_header_size
      record.data_offset_high = 0
      record.first_file_index = indices.min
      record.last_file_index = indices.max
      record.first_file_offset = first.offset
      record.first_file_offset_high = 0
      record.first_file_size_expanded = part_size(first)
      record.first_file_size_expanded_high = 0
      record.first_file_size_compressed = part_size(first)
      record.first_file_size_compressed_high = 0
      record.last_file_offset = last.offset
      record.last_file_offset_high = 0
      record.last_file_size_expanded = part_size(last)
      record.last_file_size_expanded_high = 0
      record.last_file_size_compressed = part_size(last)
      record.last_file_size_compressed_high = 0
      record.to_binary_s
    end

    # For split parts the reader uses the part's byte count for both fields
    def part_size(entry)
      if entry.file.parts.size > 1
        entry.part.bytesize
      elsif entry.file.flags.anybits?(Omnizip::Formats::Constants::INSTALLSHIELD_FILE_COMPRESSED)
        entry.file.payload.bytesize
      else
        entry.file.data.bytesize
      end
    end

    def version_word
      if @version < 5
        (0x01000000 | (@version << 12) | 0x101)
      elsif @version == 5
        0x01005201
      else
        (0x02000000 | (@version * 100))
      end
    end

    def encode_string(value)
      string = value.to_s
      if @version >= 17
        string.encode(Encoding::UTF_16LE).b + "\0\0".b
      else
        string.encode(Encoding::Windows_1252).b + "\0".b
      end
    end
  end

  # Convenience helper: build a cabinet set
  #
  # @param dir [String] Destination directory
  # @param version [Integer] Header major version
  # @param directories [Array<String>] Directory names
  # @param files [Array<Hash>] File specifications
  # @param components [Array<Hash>] Component specifications
  # @param file_groups [Array<Hash>] File group specifications
  # @return [String] Path to data1.hdr
  def self.build(dir, version:, directories:, files:, components: [], file_groups: [])
    Builder.new(
      version: version,
      directories: directories,
      files: files,
      components: components,
      file_groups: file_groups,
    ).write(dir)
  end
end
