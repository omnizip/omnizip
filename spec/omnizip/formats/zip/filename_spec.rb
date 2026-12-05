# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "zlib"
require_relative "../../../../lib/omnizip/formats/zip/central_directory_header"
require_relative "../../../../lib/omnizip/formats/zip/local_file_header"
require_relative "../../../../lib/omnizip/formats/zip/end_of_central_directory"

RSpec.describe Omnizip::Formats::Zip::Filename do
  # fontist/fontist#379: a zip written by a Japanese vendor carries CP932
  # names with no UTF-8 flag; forcing UTF-8 on them left bytes the
  # filesystem refuses (Errno::EILSEQ) and the archive could not be extracted.
  let(:cp932_name) { "利用前にお読みください.txt".encode("CP932").b }
  let(:flag) { Omnizip::Formats::Zip::Constants::FLAG_UTF8 }

  it "trusts a name the entry flags as UTF-8" do
    decoded = described_class.decode("日本語.txt".b, flag)

    expect(decoded.encoding).to eq(Encoding::UTF_8)
    expect(decoded).to eq("日本語.txt")
  end

  it "keeps an unflagged ASCII name as it is" do
    expect(described_class.decode("Corporate-Logo-Bold.ttf".b, 0)).to eq("Corporate-Logo-Bold.ttf")
  end

  it "decodes an unflagged CP932 name" do
    decoded = described_class.decode(cp932_name, 0)

    expect(decoded).to eq("利用前にお読みください.txt")
    expect(decoded.valid_encoding?).to be(true)
  end

  it "yields a valid string for bytes no code page explains" do
    decoded = described_class.decode("\xff\xfe\x81".b, 0)

    expect(decoded.encoding).to eq(Encoding::UTF_8)
    expect(decoded.valid_encoding?).to be(true)
  end

  describe "an archive whose entry names are unflagged CP932" do
    def unflagged_archive(path, name)
      content = "readme"
      local = Omnizip::Formats::Zip::LocalFileHeader.new(
        version_needed: 10, flags: 0,
        compression_method: Omnizip::Formats::Zip::Constants::COMPRESSION_STORE,
        last_mod_time: 0, last_mod_date: 0x21, crc32: Zlib.crc32(content),
        compressed_size: content.bytesize, uncompressed_size: content.bytesize,
        filename: name,
      )
      central = Omnizip::Formats::Zip::CentralDirectoryHeader.new(
        version_made_by: 0x0314, version_needed: 10, flags: 0,
        compression_method: Omnizip::Formats::Zip::Constants::COMPRESSION_STORE,
        last_mod_time: 0, last_mod_date: 0x21, crc32: Zlib.crc32(content),
        compressed_size: content.bytesize, uncompressed_size: content.bytesize,
        local_header_offset: 0, filename: name,
      )
      eocd = Omnizip::Formats::Zip::EndOfCentralDirectory.new(
        total_entries_this_disk: 1, total_entries: 1,
        central_directory_size: central.to_binary.bytesize,
        central_directory_offset: local.to_binary.bytesize + content.bytesize,
      )
      File.binwrite(path, local.to_binary + content + central.to_binary + eocd.to_binary)
    end

    it "extracts the entry under its decoded name" do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, "jp.zip")
        unflagged_archive(archive, cp932_name)
        out = File.join(dir, "out")

        Omnizip::Formats::Zip::Reader.new(archive).tap(&:read).extract_all(out)

        extracted = Dir.children(out)
        expect(extracted).to eq(["利用前にお読みください.txt"])
        expect(File.read(File.join(out, extracted.first))).to eq("readme")
      end
    end
  end
end
