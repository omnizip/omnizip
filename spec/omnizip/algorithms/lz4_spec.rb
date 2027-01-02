# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::LZ4 do
  describe ".metadata" do
    it "returns algorithm metadata" do
      metadata = described_class.metadata

      expect(metadata).to be_a(Omnizip::Models::AlgorithmMetadata)
      expect(metadata.name).to eq("lz4")
      expect(metadata.version).to eq("1.0.0")
    end
  end

  describe "LZ4HC metadata" do
    it "returns lz4hc metadata" do
      expect(Omnizip::Algorithms::LZ4HC.metadata.name).to eq("lz4hc")
    end
  end

  context "with the Rust engine backend" do
    before do
      skip "Rust backend unavailable" unless Omnizip::Implementations::Rust::Library.available?
    end

    it "round-trips text through the class helpers" do
      data = "LZ4 deterministic payload line\n" * 120
      compressed = described_class.compress(data)
      expect(described_class.decompress(compressed)).to eq(data)
    end

    it "produces deterministic bytes" do
      data = (0..4095).map { |i| ((i * 17) + 5) & 0xff }.pack("C*")
      expect(described_class.compress(data)).to eq(described_class.compress(data))
    end

    it "round-trips LZ4HC at multiple levels" do
      data = "LZ4HC payload with repeats " * 80
      [1, 9, 12].each do |level|
        compressed = Omnizip::Algorithms::LZ4HC.compress(data, level: level)
        expect(Omnizip::Algorithms::LZ4HC.decompress(compressed)).to eq(data)
      end
    end

    it "round-trips empty input" do
      compressed = described_class.compress("")
      expect(described_class.decompress(compressed)).to eq("")
    end
  end

  context "without the Rust engine backend" do
    it "raises a clear error instead of silently changing format" do
      previous = ENV.fetch("OMNIZIP_NO_RUST", nil)
      ENV["OMNIZIP_NO_RUST"] = "1"
      expect { described_class.compress("abc") }
        .to raise_error(Omnizip::CompressionError, /requires the Rust engine backend/)
    ensure
      previous.nil? ? ENV.delete("OMNIZIP_NO_RUST") : ENV["OMNIZIP_NO_RUST"] = previous
    end
  end
end
