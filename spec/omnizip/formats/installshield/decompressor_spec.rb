# frozen_string_literal: true

require "spec_helper"
require "digest"
require "tmpdir"
require "fileutils"
require_relative "../support/installshield_fixture_builder"

RSpec.describe Omnizip::Formats::InstallShield::Decompressor do
  let(:dir) { Dir.mktmpdir("installshield-decompressor") }
  let(:output_dir) { File.join(dir, "out") }
  let(:decompressor) { described_class.new }
  let(:payload) { Array.new(256, &:chr).join.b * 300 }

  after { FileUtils.remove_entry(dir) }

  def build_set(**)
    InstallShieldFixtureBuilder.build(dir, **)
  end

  def build_and_parse(**)
    header = build_set(**)
    [decompressor.open(header), header]
  end

  def extract(cabinet, file, name: "extracted.bin", compression_type: nil)
    path = File.join(output_dir, name)
    written = decompressor.extract_file(
      cabinet,
      file,
      path,
      compression_type: compression_type,
    )
    [path, written]
  end

  describe "#extract_file with stored files" do
    it "writes the original bytes" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "stored.bin", data: payload, compression: :stored }],
      )

      path, written = extract(cabinet, cabinet.files[0])

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "writes an empty file" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "empty.bin", data: "", compression: :stored }],
      )

      path, written = extract(cabinet, cabinet.files[0])

      expect(written).to eq(0)
      expect(File.binread(path)).to eq("")
    end

    it "preserves directories in the output path" do
      cabinet, = build_and_parse(
        version: 5,
        directories: ["Program Files", "Program Files\\Sub"],
        files: [
          { name: "readme.txt", data: "hello", compression: :stored, directory: 1 },
        ],
      )

      path, = extract(cabinet, cabinet.files[0], name: "readme.txt")

      expect(path).to eq(File.join(output_dir, "readme.txt"))
      expect(File.binread(path)).to eq("hello")
      expect(cabinet.files[0].name).to eq("Program Files\\Sub\\readme.txt")
    end

    it "rejects an unsafe file name during extract_all" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "..\\..\\evil.txt", data: "evil", compression: :stored }],
      )

      result = decompressor.extract_all(cabinet, output_dir)

      expect(result[:extracted]).to eq(0)
      expect(result[:failed]).to eq(1)
      expect(result[:failures].first[:error].message)
        .to include("Unsafe InstallShield file name")
    end
  end

  describe "#extract_file with MSZIP files" do
    it "inflates a multi-frame stream" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "mszip.bin", data: payload, compression: :mszip }],
      )
      file = cabinet.files[0]

      expect(file.compressed?).to be(true)
      expect(file.compression_name).to eq("mszip")
      expect(file.compressed_size).to be < file.expanded_size

      path, written = extract(cabinet, file)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "inflates an obfuscated stream" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [
          { name: "secret.bin", data: payload, compression: :mszip, obfuscated: true },
        ],
      )
      file = cabinet.files[0]

      expect(file.obfuscated?).to be(true)
      expect(file.flags_description).to eq("obfuscated, compressed")

      path, written = extract(cabinet, file)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "rejects a compressed file that carries no data" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "hollow.bin", data: "", compression: :mszip }],
      )

      expect { extract(cabinet, cabinet.files[0]) }
        .to raise_error(Omnizip::Formats::ParseError, /marked compressed but has no data/)
    end

    it "rejects stored extraction of a compressed file" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "mszip.bin", data: payload, compression: :mszip }],
      )

      expect { extract(cabinet, cabinet.files[0], compression_type: :stored) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /stored extraction is not valid/)
    end
  end

  describe "#extract_file with LZX files" do
    it "inflates an LZX stream when the caller selects LZX" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [{ name: "lzx.bin", data: payload, compression: :lzx }],
      )

      path, written = extract(cabinet, cabinet.files[0], compression_type: :lzx)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "accepts the numeric compression type" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [{ name: "lzx.bin", data: payload, compression: :lzx }],
      )

      path, written = extract(
        cabinet,
        cabinet.files[0],
        compression_type: Omnizip::Formats::Constants::INSTALLSHIELD_COMP_LZX,
      )

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "rejects an unknown compression type" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [{ name: "lzx.bin", data: payload, compression: :lzx }],
      )

      expect { extract(cabinet, cabinet.files[0], compression_type: :quantum) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /compression type/)
    end

    it "rejects decompression of a stored file as LZX" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [{ name: "stored.bin", data: payload, compression: :stored }],
      )

      expect { extract(cabinet, cabinet.files[0], compression_type: :lzx) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /not compressed/)
    end
  end

  describe "#extract_file with split files" do
    it "reassembles a version 6 file split across two volumes" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          { name: "split.bin", data: payload, compression: :mszip, split: 2 },
          { name: "tail.bin", data: "tail", compression: :stored, volume: 2 },
        ],
      )
      file = cabinet.files[0]

      expect(file.split?).to be(true)
      expect(File.exist?(File.join(dir, "data1.cab"))).to be(true)
      expect(File.exist?(File.join(dir, "data2.cab"))).to be(true)

      path, written = extract(cabinet, file)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "infers a split version 5 file from the volume headers" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [
          { name: "split.bin", data: payload, compression: :mszip, split: 2 },
          { name: "tail.bin", data: "tail", compression: :stored, volume: 2 },
        ],
      )
      file = cabinet.files[0]

      # Version 5 descriptors carry no split flag; the reader infers it.
      expect(file.flags & Omnizip::Formats::Constants::INSTALLSHIELD_FILE_SPLIT).to eq(0)

      path, written = extract(cabinet, file)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
      expect(file.split?).to be(true)
    end

    it "reassembles a split stored version 5 file" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [
          { name: "split.bin", data: payload, compression: :stored, split: 2 },
          { name: "tail.bin", data: "tail", compression: :stored, volume: 2 },
        ],
      )

      path, written = extract(cabinet, cabinet.files[0])

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end

    it "raises an IO error when the next volume is missing" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          { name: "split.bin", data: payload, compression: :mszip, split: 2 },
          { name: "tail.bin", data: "tail", compression: :stored, volume: 2 },
        ],
      )
      File.delete(File.join(dir, "data2.cab"))

      expect { extract(cabinet, cabinet.files[0]) }
        .to raise_error(Omnizip::Formats::IOError, /volume not found/)
    end

    it "rejects a volume truncated below the declared data range" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "stored.bin", data: payload, compression: :stored }],
      )
      volume = File.join(dir, "data1.cab")
      File.truncate(volume, 62)

      expect { extract(cabinet, cabinet.files[0]) }
        .to raise_error(Omnizip::Formats::ParseError, /out of bounds/)
    end
  end

  describe "#extract_file with linked files" do
    it "follows a link to the target file's data" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          { name: "target.bin", data: payload, compression: :stored },
          {
            name: "linked.bin",
            data: "unused",
            compression: :stored,
            link_previous: 0,
            link_flags: Omnizip::Formats::Constants::INSTALLSHIELD_LINK_PREV,
          },
        ],
      )
      linked = cabinet.files[1]

      expect(linked.linked?).to be(true)

      path, written = extract(cabinet, linked)

      expect(written).to eq(payload.bytesize)
      expect(File.binread(path)).to eq(payload)
    end
  end

  describe "#extract_file with integrity failures" do
    it "raises a checksum error when the MD5 does not match" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          {
            name: "bad.bin",
            data: payload,
            compression: :stored,
            md5: Digest::MD5.digest("not the payload"),
          },
        ],
      )

      expect { extract(cabinet, cabinet.files[0]) }
        .to raise_error(Omnizip::Formats::ChecksumError, /MD5 checksum failure/)
    end

    it "raises when the expanded size is overstated" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          {
            name: "short.bin",
            data: payload,
            compression: :mszip,
            expanded_size: payload.bytesize + 1,
          },
        ],
      )

      expect { extract(cabinet, cabinet.files[0]) }
        .to raise_error(Omnizip::Formats::DecompressionError)
    end
  end

  describe "#extract_all" do
    it "extracts every valid file into the output directory" do
      cabinet, = build_and_parse(
        version: 5,
        directories: ["Program Files"],
        files: [
          { name: "readme.txt", data: "readme", compression: :stored, directory: 0 },
          { name: "app.exe", data: payload, compression: :mszip, directory: 0 },
        ],
      )

      result = decompressor.extract_all(cabinet, output_dir)

      expect(result[:extracted]).to eq(2)
      expect(result[:failed]).to eq(0)
      expect(File.binread(File.join(output_dir, "Program Files", "readme.txt")))
        .to eq("readme")
      expect(File.binread(File.join(output_dir, "Program Files", "app.exe")))
        .to eq(payload)
    end

    it "applies an LZX override only to compressed files" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          { name: "stored.bin", data: "plain", compression: :stored },
          { name: "lzx.bin", data: payload, compression: :lzx },
        ],
      )

      result = decompressor.extract_all(cabinet, output_dir, compression_type: :lzx)

      expect(result[:extracted]).to eq(2)
      expect(result[:failed]).to eq(0)
      expect(File.binread(File.join(output_dir, "stored.bin"))).to eq("plain")
      expect(File.binread(File.join(output_dir, "lzx.bin"))).to eq(payload)
    end

    it "collects failures instead of aborting the whole set" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          { name: "good.bin", data: "good", compression: :stored },
          { name: "..\\evil.bin", data: "evil", compression: :stored },
        ],
      )

      result = decompressor.extract_all(cabinet, output_dir)

      expect(result[:extracted]).to eq(1)
      expect(result[:failed]).to eq(1)
      expect(result[:failures].first[:error]).to be_a(Omnizip::Formats::ParseError)
    end
  end

  describe "#test_file and #test_all" do
    it "decompresses without writing to disk and returns the expanded size" do
      cabinet, = build_and_parse(
        version: 5,
        directories: [""],
        files: [{ name: "mszip.bin", data: payload, compression: :mszip }],
      )

      expect(decompressor.test_file(cabinet, cabinet.files[0]))
        .to eq(payload.bytesize)
      expect(Dir.children(dir)).not_to include("out")
    end

    it "verifies LZX files when the caller selects LZX" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [{ name: "lzx.bin", data: payload, compression: :lzx }],
      )

      expect(decompressor.test_file(cabinet, cabinet.files[0], compression_type: :lzx))
        .to eq(payload.bytesize)
    end

    it "reports failures from test_all" do
      cabinet, = build_and_parse(
        version: 6,
        directories: [""],
        files: [
          {
            name: "bad.bin",
            data: payload,
            compression: :stored,
            md5: Digest::MD5.digest("wrong"),
          },
        ],
      )

      result = decompressor.test_all(cabinet)

      expect(result[:tested]).to eq(0)
      expect(result[:failed]).to eq(1)
    end
  end
end
