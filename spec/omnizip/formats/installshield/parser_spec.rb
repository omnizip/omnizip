# frozen_string_literal: true

require "spec_helper"
require "digest"
require "tmpdir"
require "fileutils"
require_relative "../support/installshield_fixture_builder"

RSpec.describe Omnizip::Formats::InstallShield::Parser do
  let(:dir) { Dir.mktmpdir("installshield-parser") }
  let(:parser) { described_class.new }

  after { FileUtils.remove_entry(dir) }

  def build_set(**)
    InstallShieldFixtureBuilder.build(dir, **)
  end

  describe "#initialize" do
    it "uses the provided IO system" do
      io_system = Omnizip::Formats::System::IOSystem.new
      expect(described_class.new(io_system).io_system).to eq(io_system)
    end

    it "creates a default IO system" do
      expect(parser.io_system).to be_a(Omnizip::Formats::System::IOSystem)
    end
  end

  describe "#parse with a version 5 header" do
    let(:payload) { ("InstallShield cabinet payload. " * 12).b }
    let(:header) do
      build_set(
        version: 5,
        directories: ["Program Files", "Shared"],
        files: [
          { name: "readme.txt", data: payload, compression: :stored, directory: 0 },
          { name: "app.exe", data: payload * 2, compression: :mszip, directory: 1 },
          { name: "uninstall.exe", data: "uninstall", compression: :stored, directory: 0 },
        ],
        components: [{ name: "Default", file_groups: ["Program Files", "Shared Files"] }],
        file_groups: [
          { name: "Program Files", first_file: 0, last_file: 0 },
          { name: "Shared Files", first_file: 1, last_file: 2 },
        ],
      )
    end
    let(:cabinet) { parser.parse(header) }

    it "parses the common header" do
      expect(cabinet.major_version).to eq(5)
      expect(cabinet.version).to eq(0x01005201)
      expect(cabinet.volume_info).to eq(0)
      expect(cabinet.cab_descriptor_offset).to be_positive
      expect(cabinet.cab_descriptor_size).to be_positive
      expect(cabinet.header_path).to eq(header)
    end

    it "parses directories" do
      expect(cabinet.directories).to eq(["Program Files", "Shared"])
      expect(cabinet.directory_name(0)).to eq("Program Files")
      expect(cabinet.directory_name(1)).to eq("Shared")
      expect(cabinet.directory_name(2)).to be_nil
    end

    it "parses components and their file groups" do
      expect(cabinet.component_names).to eq(["Default"])
      expect(cabinet.components.first.file_group_names)
        .to eq(["Program Files", "Shared Files"])
      expect(cabinet.components.first.to_s).to eq("Default (2 file groups)")
    end

    it "parses file groups and their file ranges" do
      expect(cabinet.file_group_names).to eq(["Program Files", "Shared Files"])
      expect(cabinet.file_groups[0].first_file).to eq(0)
      expect(cabinet.file_groups[0].last_file).to eq(0)
      expect(cabinet.file_groups[1].includes?(2)).to be(true)
      expect(cabinet.file_groups[1].includes?(0)).to be(false)
      expect(cabinet.file_groups[0].file_count).to eq(1)
      expect(cabinet.file_groups[0].empty?).to be(false)
    end

    it "parses file descriptors" do
      expect(cabinet.files.size).to eq(3)
      expect(cabinet.file_count).to eq(3)
      expect(cabinet.raw_file_count).to eq(3)

      readme = cabinet.files[0]
      expect(readme.name).to eq("Program Files\\readme.txt")
      expect(readme.filename).to eq("readme.txt")
      expect(readme.directory).to eq("Program Files")
      expect(readme.expanded_size).to eq(payload.bytesize)
      expect(readme.compressed_size).to eq(payload.bytesize)
      expect(readme.flags).to eq(0)
      expect(readme.compression_name).to eq("stored")
      expect(readme.volume).to eq(1)
      expect(readme.datetime).to be_nil
      expect(readme.to_s).to eq("Program Files\\readme.txt (#{payload.bytesize} bytes)")

      app = cabinet.files[1]
      expect(app.directory).to eq("Shared")
      expect(app.expanded_size).to eq(payload.bytesize * 2)
      expect(app.compressed?).to be(true)
      expect(app.compression_name).to eq("mszip")
    end

    it "computes the total expanded size" do
      expected = (payload.bytesize * 3) + "uninstall".bytesize
      expect(cabinet.total_size).to eq(expected)
    end

    it "reports files outside every file group as common data" do
      expect(cabinet.common_data_files).to be_empty
    end

    it "parses header bytes directly" do
      parsed = parser.parse_data(File.binread(header), header)
      expect(parsed.major_version).to eq(5)
      expect(parsed.files.size).to eq(3)
    end
  end

  describe "#parse with a version 6 header" do
    let(:payload) { ("Version six payload. " * 30).b }
    let(:header) do
      build_set(
        version: 6,
        directories: [""],
        files: [
          { name: "data.bin", data: payload, compression: :stored },
          { name: "compressed.bin", data: payload * 2, compression: :mszip },
        ],
        components: [{ name: "Core", file_groups: ["Core Files"] }],
        file_groups: [{ name: "Core Files", first_file: 0, last_file: 1 }],
      )
    end
    let(:cabinet) { parser.parse(header) }

    it "reports the major version" do
      expect(cabinet.major_version).to eq(6)
    end

    it "records the MD5 digest of each file" do
      expect(cabinet.files[0].md5).to eq(Digest::MD5.digest(payload))
      expect(cabinet.files[1].md5).to eq(Digest::MD5.digest(payload * 2))
    end

    it "leaves link fields empty by default" do
      cabinet.files.each do |file|
        expect(file.link_previous).to eq(0)
        expect(file.link_next).to eq(0)
        expect(file.link_flags).to eq(Omnizip::Formats::Constants::INSTALLSHIELD_LINK_NONE)
        expect(file.linked?).to be(false)
      end
    end

    it "resolves a file in the root directory to its bare name" do
      expect(cabinet.files[0].name).to eq("data.bin")
    end
  end

  describe "#parse with an unsupported version" do
    it "rejects a pre-5 header, naming the version" do
      header = build_set(
        version: 0,
        directories: [""],
        files: [{ name: "old.bin", data: "old", compression: :stored }],
      )

      expect { parser.parse(header) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /version 0 is not supported/)
    end

    it "rejects a header version of 20 or later, naming the version" do
      header = build_set(
        version: 20,
        directories: [""],
        files: [{ name: "new.bin", data: "new", compression: :stored }],
      )

      expect { parser.parse(header) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /version 20 is not supported/)
    end

    it "rejects an unrecognized version encoding" do
      header = build_set(
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      bytes = File.binread(header)
      bytes[4, 4] = [0x03000000].pack("V")
      File.binwrite(header, bytes)

      expect { parser.parse(header) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /not recognized/)
    end
  end

  describe "#parse with malformed input" do
    it "rejects an empty header file" do
      path = File.join(dir, "empty.hdr")
      File.binwrite(path, "")

      expect { parser.parse(path) }
        .to raise_error(Omnizip::Formats::ParseError, /empty/)
    end

    it "rejects a header smaller than the common header" do
      path = File.join(dir, "short.hdr")
      File.binwrite(path, "ISc(")

      expect { parser.parse(path) }
        .to raise_error(Omnizip::Formats::ParseError, /too small/)
    end

    it "rejects an invalid signature" do
      path = File.join(dir, "bad.hdr")
      File.binwrite(path, "NOPE#{"\0" * 32}")

      expect { parser.parse(path) }
        .to raise_error(Omnizip::Formats::ParseError, /Invalid InstallShield signature/)
    end

    it "rejects a header truncated inside the cab descriptor" do
      header = build_set(
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      File.binwrite(header, File.binread(header).byteslice(0, 0x120))

      expect { parser.parse(header) }
        .to raise_error(Omnizip::Formats::ParseError, /cab descriptor.*out of bounds/)
    end

    it "rejects a data volume passed instead of the header" do
      build_set(
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      volume = File.join(dir, "data1.cab")

      expect { parser.parse(volume) }
        .to raise_error(Omnizip::Formats::ParseError, /pass the header file/)
    end

    it "rejects an absurd file count" do
      header = build_set(
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      bytes = File.binread(header)
      # cab descriptor starts at 0x100; file_count is at descriptor offset 0x28
      bytes[0x100 + 0x28, 4] = [0xFFFFFFF].pack("V")
      File.binwrite(header, bytes)

      expect { parser.parse(header) }
        .to raise_error(Omnizip::Formats::ParseError, /file count is too large/)
    end

    it "does not find a header that does not exist" do
      expect { parser.parse(File.join(dir, "missing.hdr")) }
        .to raise_error(Omnizip::Formats::IOError)
    end
  end
end
