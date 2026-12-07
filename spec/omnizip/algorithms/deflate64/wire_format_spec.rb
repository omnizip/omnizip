# frozen_string_literal: true

require "spec_helper"
require "digest"
require "tmpdir"
require "yaml"

DEFLATE64_WIRE_FIXTURES = File.expand_path("../../../fixtures/deflate64", __dir__)

RSpec.describe Omnizip::Algorithms::Deflate64 do
  def fixture_manifest
    YAML.safe_load_file(File.join(DEFLATE64_WIRE_FIXTURES, "MANIFEST.yml"))
  end

  def seven_zip_available?
    command_available?("7zz")
  end

  def seven_zip_member(dir, name, data)
    plaintext = File.join(dir, name)
    File.binwrite(plaintext, data)
    archive = File.join(dir, "#{name}.zip")
    system("7zz", "a", "-mm=Deflate64", "-tzip", archive, plaintext,
           out: File::NULL, err: File::NULL) or raise "7zz a failed"
    zip = File.binread(archive)
    offset = zip.index("PK\x03\x04".b)
    version, _flags, compression, _time, _date, _crc, csize, _usize, nlen,
      elen = zip[offset + 4, 26].unpack("vvvvvVVVvv")
    expect(version).to be >= 21
    expect(compression).to eq(9)
    zip[offset + 30 + nlen + elen, csize]
  end

  describe "frozen oracle fixtures" do
    it "ships a manifest and binary fixtures" do
      manifest = fixture_manifest

      expect(manifest["fixtures"]).not_to be_empty
      manifest["fixtures"].each do |entry|
        expect(File.file?(File.join(DEFLATE64_WIRE_FIXTURES, entry["file"])))
          .to be(true), "missing fixture #{entry['file']}"
      end
    end

    it "decodes each fixture to its recorded plaintext SHA-256" do
      fixture_manifest["fixtures"].each do |entry|
        stream = File.binread(File.join(DEFLATE64_WIRE_FIXTURES, entry["file"]))
        decoded = described_class.decompress(stream)

        expect(decoded.bytesize).to eq(entry["plaintext_size"]),
                                    "size mismatch for #{entry['file']}"
        expect(Digest::SHA256.hexdigest(decoded))
          .to eq(entry["plaintext_sha256"]),
              "SHA-256 mismatch for #{entry['file']}"
      end
    end

    it "decodes the short literal fixture exactly" do
      stream = File.binread(File.join(DEFLATE64_WIRE_FIXTURES,
                                      "short_literal.d64"))

      expect(described_class.decompress(stream))
        .to eq("The quick brown fox jumps over the lazy dog. " * 40)
    end

    it "decodes the empty stream fixture" do
      stream = File.binread(File.join(DEFLATE64_WIRE_FIXTURES, "empty.d64"))

      expect(described_class.decompress(stream)).to eq("")
    end

    it "decodes the 65,538-byte match fixture (length code 285)" do
      stream = File.binread(File.join(DEFLATE64_WIRE_FIXTURES,
                                      "length_285.d64"))

      expect(described_class.decompress(stream)).to eq("A" * 65_539)
    end
  end

  describe "malformed streams" do
    it "rejects the reserved block type" do
      expect { described_class.decompress("\x07") }
        .to raise_error(Omnizip::DecompressionError, /block type 3/)
    end

    it "rejects a truncated stream" do
      expect { described_class.decompress("\x03") }
        .to raise_error(Omnizip::DecompressionError, /truncated/)
    end

    it "rejects a stored block whose LEN/NLEN do not complement" do
      expect { described_class.decompress("\x01\x01\x00\x00\x00") }
        .to raise_error(Omnizip::DecompressionError, /LEN\/NLEN/)
    end

    it "rejects a distance reaching past the output" do
      expect { described_class.decompress(["030200"].pack("H*")) }
        .to raise_error(Omnizip::DecompressionError, /distance 1 exceeds/)
    end

    it "rejects length code 286" do
      expect { described_class.decompress(["731c0300"].pack("H*")) }
        .to raise_error(Omnizip::DecompressionError,
                        /invalid Deflate64 length code 286/)
    end
  end

  describe "live 7-Zip interop" do
    before do
      skip "7zz (official 7-Zip) not available" unless seven_zip_available?
    end

    it "decodes a 7zz-produced method-9 member byte-identically" do
      original = Random.new(3).bytes(40_000) * 2

      Dir.mktmpdir("omnizip_d64_interop") do |dir|
        stream = seven_zip_member(dir, "distance_30.bin", original)

        expect(described_class.decompress(stream)).to eq(original)
      end
    end

    it "decodes a 7zz-produced multi-block member with stored blocks" do
      original = Random.new(4).bytes(60_000) * 2

      Dir.mktmpdir("omnizip_d64_interop") do |dir|
        stream = seven_zip_member(dir, "distance_31.bin", original)

        expect(described_class.decompress(stream)).to eq(original)
      end
    end

    it "decodes a multi-MB member spanning several blocks" do
      original = Random.new(5).bytes(60_000) * 45

      Dir.mktmpdir("omnizip_d64_interop") do |dir|
        stream = seven_zip_member(dir, "multi_block.bin", original)

        expect(described_class.decompress(stream)).to eq(original)
      end
    end
  end
end
