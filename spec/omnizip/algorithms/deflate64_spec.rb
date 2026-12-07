# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::Deflate64 do
  describe ".metadata" do
    it "returns algorithm metadata" do
      metadata = described_class.metadata

      expect(metadata).to be_a(Omnizip::Models::AlgorithmMetadata)
      expect(metadata.name).to eq("deflate64")
      expect(metadata.description).to eq("Enhanced Deflate with 64KB window")
      expect(metadata.version).to eq("1.0.0")
    end
  end

  describe ".dictionary_size" do
    it "returns 64KB" do
      expect(described_class.dictionary_size).to eq(65_536)
    end
  end

  describe ".compression_method" do
    it "returns method 9 for ZIP" do
      expect(described_class.compression_method).to eq(9)
    end
  end

  describe "wire format" do
    it "opens with a final dynamic block (BFINAL=1, BTYPE=10)" do
      compressed = described_class.compress("Hello, wire format! " * 20)

      expect(compressed.getbyte(0) & 0x07).to eq(0b101)
    end

    it "does not emit a zlib wrapper" do
      compressed = described_class.compress("Hello, wire format! " * 20)

      expect(compressed.getbyte(0)).not_to eq(0x78)
    end
  end

  describe "#compress and #decompress" do
    let(:algorithm) { described_class.new }

    def round_trip(original)
      compressed = StringIO.new
      decompressed = StringIO.new

      algorithm.compress(StringIO.new(original), compressed)
      algorithm.decompress(StringIO.new(compressed.string), decompressed)

      decompressed.string
    end

    context "with simple text data" do
      it "compresses and decompresses correctly" do
        expect(round_trip("Hello, World! " * 100))
          .to eq("Hello, World! " * 100)
      end
    end

    context "with repetitive data" do
      it "achieves good compression ratio" do
        original = "A" * 10_000
        compressed = StringIO.new
        algorithm.compress(StringIO.new(original), compressed)

        ratio = compressed.string.bytesize.to_f / original.bytesize
        expect(ratio).to be < 0.1
      end

      it "round-trips a match longer than 258 bytes (length code 285)" do
        original = "A" * 700_000

        expect(round_trip(original)).to eq(original)
      end
    end

    context "with random data" do
      it "handles incompressible data" do
        original = Random.new(1).bytes(1000)

        expect(round_trip(original)).to eq(original)
      end
    end

    context "with empty data" do
      it "handles empty input" do
        expect(round_trip("")).to eq("")
      end

      it "emits a decodable empty stream rather than zero bytes" do
        compressed = described_class.compress("")

        expect(compressed).not_to be_empty
        expect(described_class.decompress(compressed)).to eq("")
      end
    end

    context "with a repeat beyond 32 KiB" do
      it "round-trips a 64 KiB-window match" do
        original = Random.new(2).bytes(40_000) * 2

        expect(round_trip(original)).to eq(original)
      end
    end

    context "with large data requiring 64KB window" do
      it "uses the extended dictionary" do
        chunk = "Pattern #{rand(1000)} " * 100
        original = (chunk * 100).slice(0, 70_000)

        expect(round_trip(original)).to eq(original)
      end
    end
  end

  describe "round-trip compression" do
    it "preserves data integrity" do
      test_cases = [
        "a",
        "ab",
        "abc",
        "Hello, World!",
        "The quick brown fox jumps over the lazy dog",
        "Lorem ipsum " * 500,
        "\x00\x01\x02\x03\x04\x05" * 100,
      ]

      test_cases.each do |original|
        expect(described_class.decompress(described_class.compress(original)))
          .to eq(original), "Failed for input: #{original.inspect}"
      end
    end
  end

  describe "algorithm registration" do
    it "is registered in AlgorithmRegistry" do
      algorithm = Omnizip::AlgorithmRegistry.get(:deflate64)

      expect(algorithm).to eq(described_class)
    end
  end
end
