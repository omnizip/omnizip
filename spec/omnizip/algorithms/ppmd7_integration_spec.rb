# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Omnizip::Algorithms::PPMd7 do
  let(:text) do
    "The quick brown fox jumps over the lazy dog. " \
    "Pack my box with five dozen liquor jugs." * 10
  end

  # Forces the pure-Ruby tier for the describes that pin it.
  def force_ruby_tier
    previous = ENV.fetch("OMNIZIP_BACKEND", nil)
    ENV["OMNIZIP_BACKEND"] = "ruby"
    yield
  ensure
    ENV["OMNIZIP_BACKEND"] = previous
  end

  describe "pure-Ruby codec" do
    around do |example|
      force_ruby_tier { example.run }
    end

    let(:codec) { described_class::Codec }

    it "round-trips text at every supported order" do
      (1..16).each do |order|
        compressed = codec.compress(text, order)
        expect(codec.decompress(compressed, text.bytesize)).to eq(text)
      end
    end

    it "round-trips empty, single-byte, all-256-value, binary and repetitive inputs" do
      inputs = [
        "",
        "X",
        (0..255).to_a.pack("C*"),
        [0, 0, 0, 0, 0, 255].pack("C*") * 200,
        "A" * 1000,
        (0..20_000).map { |i| (i * 7919) % 251 }.pack("C*"),
      ]
      inputs.each do |data|
        compressed = codec.compress(data, 4)
        expect(codec.decompress(compressed, data.bytesize)).to eq(data)
      end
    end

    it "writes the engine's container: magic, order, u32 LE size, bitstream" do
      compressed = codec.compress("hello", 4)
      expect(compressed.encoding).to eq(Encoding::BINARY)
      expect(compressed.byteslice(0, 5)).to eq("PPMD\0".b)
      expect(compressed.getbyte(5)).to eq(4)
      expect(compressed.byteslice(6, 4).unpack1("V")).to eq(5)
      expect(compressed.bytesize).to be > 10
      expect(codec.compress("", 4).bytesize).to eq(10)
    end

    it "is deterministic" do
      expect(codec.compress(text, 6)).to eq(codec.compress(text, 6))
    end

    it "compresses text below its size" do
      expect(codec.compress(text, 6).bytesize).to be < text.bytesize / 4
    end

    it "rejects bad magic, truncation, size mismatches and orders outside 1..16" do
      expect { codec.decompress("XXXXX\x06\x05\x00\x00\x00rest") }
        .to raise_error(Omnizip::DecompressionError, /bad magic/)
      expect { codec.decompress("PPMD") }
        .to raise_error(Omnizip::DecompressionError, /too short/)
      expect { codec.decompress(codec.compress("hello", 4), 10) }
        .to raise_error(Omnizip::DecompressionError, /size mismatch/)
      expect { codec.compress("hello", 0) }
        .to raise_error(Omnizip::CompressionError, /order 0/)
      expect { codec.compress("hello", 17) }
        .to raise_error(Omnizip::CompressionError, /order 17/)
    end

    it "maps levels to orders the way the engine does" do
      expect(codec.level_to_order(0)).to eq(2)
      expect(codec.level_to_order(6)).to eq(4)
      expect(codec.level_to_order(12)).to eq(6)
      expect(codec.level_to_order(22)).to eq(8)
    end
  end

  describe "facade on the pure-Ruby tier" do
    around do |example|
      force_ruby_tier { example.run }
    end

    it "round-trips through .compress / .decompress with options" do
      compressed = described_class.compress(text, model_order: 6, mem_size: 1 << 24)
      expect(compressed.byteslice(0, 5)).to eq("PPMD\0".b)
      expect(described_class.decompress(compressed, model_order: 6, mem_size: 1 << 24))
        .to eq(text)
    end

    it "round-trips through the streaming Encoder and Decoder" do
      output = StringIO.new(+"")
      described_class::Encoder.new(output, model_order: 4).encode_stream(StringIO.new(text))
      decoded = described_class::Decoder.new(StringIO.new(output.string)).decode_stream
      expect(decoded).to eq(text)
    end
  end

  describe "parity with the Rust engine" do
    before do
      skip "no cdylib loaded" unless Omnizip::Implementations::Rust::Library.available?
    end

    let(:engine) { Omnizip::Implementations::Rust::Library.instance }

    it "emits byte-identical containers and each tier decodes the other's" do
      inputs = [
        text,
        (0..255).to_a.pack("C*"),
        [0, 0, 0, 0, 0, 255].pack("C*") * 200,
        "A" * 1000,
      ]
      orders = [2, 4, 6, 8]
      inputs.each do |data|
        orders.each do |order|
          name = "ppmd7:o#{order}:m#{1 << 24}"
          ruby = described_class::Codec.compress(data, order, 1 << 24)
          rust = engine.compress(name, data, order)
          expect(ruby).to eq(rust), "Ruby and Rust PPMd7 differ (order #{order}, #{data.bytesize} B)"
          expect(engine.decompress(name, ruby, data.bytesize)).to eq(data)
          expect(described_class::Codec.decompress(rust, data.bytesize, 1 << 24)).to eq(data)
        end
      end
    end

    it "routes the facade through the engine on the main Ractor and still round-trips" do
      compressed = described_class.compress(text)
      expect(Omnizip::Backends.for("ppmd7", :encode).to_s).to eq("Omnizip::Backends::RustBackend")
      expect(described_class.decompress(compressed)).to eq(text)
    end
  end
end
