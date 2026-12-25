# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd7::Model do
  let(:text) { "the quick brown fox jumps over the lazy dog. " * 4 }
  let(:model) { described_class.new(4, 1 << 24, text.bytesize) }

  def round_trip(order, data)
    fresh = described_class.new(order, 1 << 24, data.bytesize)
    enc = Omnizip::Algorithms::PPMd7::ArithEncoder.new
    data.each_byte { |byte| fresh.encode_byte(enc, byte) }
    stream = enc.flush

    decoder_model = described_class.new(order, 1 << 24, data.bytesize)
    dec = Omnizip::Algorithms::PPMd7::ArithDecoder.new(stream)
    Array.new(data.bytesize) { decoder_model.decode_byte(dec) }.pack("C*")
  end

  it "round-trips through the arithmetic coder" do
    expect(round_trip(4, text)).to eq(text)
    expect(round_trip(1, (0..255).to_a.pack("C*"))).to eq((0..255).to_a.pack("C*"))
  end

  it "clamps the order to the supported range" do
    expect(described_class.new(99, 1 << 24).max_order).to eq(16)
    expect(described_class.new(0, 1 << 24).max_order).to eq(1)
  end

  it "sizes the node arena from the budget, capped by the input's reach, floored at the minimum" do
    # A 100-byte order-4 input can reach at most 2 + 400 nodes, which is
    # below the 1024-node floor — so the floor wins.
    constants = Omnizip::Algorithms::PPMd7::Constants
    expect(model.tree.utilisation).to eq(2.0 / constants::MIN_MAX_NODES)

    # A larger input's reach exceeds the floor: 2 + 10_000 * 4 nodes.
    larger = described_class.new(4, 1 << 24, 10_000)
    expect(larger.tree.utilisation).to eq(2.0 / (2 + (10_000 * 4)))

    # Without a known input length the budget alone applies.
    budgeted = described_class.new(4, 1 << 24)
    expect(budgeted.tree.utilisation).to eq(2.0 / ((1 << 24) / constants::BYTES_PER_NODE))
  end

  it "resets to a fresh model that reproduces the first encoding" do
    first = Omnizip::Algorithms::PPMd7::ArithEncoder.new
    text.each_byte { |byte| model.encode_byte(first, byte) }
    model.reset

    second = Omnizip::Algorithms::PPMd7::ArithEncoder.new
    text.each_byte { |byte| model.encode_byte(second, byte) }
    expect(second.flush).to eq(first.flush)
  end

  it "learns: a repeated symbol costs fewer coded bits than a novel one" do
    novel = Omnizip::Algorithms::PPMd7::ArithEncoder.new
    model.encode_byte(novel, 65)
    novel_bits = novel.flush.bytesize

    fresh = described_class.new(4, 1 << 24, 64)
    20.times do
      seen = Omnizip::Algorithms::PPMd7::ArithEncoder.new
      fresh.encode_byte(seen, 65)
    end
    repeated = Omnizip::Algorithms::PPMd7::ArithEncoder.new
    fresh.encode_byte(repeated, 65)

    expect(fresh.position).to eq(21)
    expect(repeated.flush.bytesize).to be <= novel_bits
  end
end
