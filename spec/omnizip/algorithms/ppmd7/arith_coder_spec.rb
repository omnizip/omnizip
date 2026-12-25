# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd7::ArithEncoder do
  let(:decoder_class) { Omnizip::Algorithms::PPMd7::ArithDecoder }

  def round_trip(bits, prob)
    enc = described_class.new
    bits.each { |bit| enc.encode_bit(prob, bit) }
    stream = enc.flush
    dec = decoder_class.new(stream)
    bits.map { dec.decode_bit(prob) }
  end

  it "round-trips single bits at half probability" do
    expect(round_trip([true], 32_768)).to eq([true])
    expect(round_trip([false], 32_768)).to eq([false])
  end

  it "round-trips skewed probabilities and long bit runs" do
    expect(round_trip([true, false], 58_982)).to eq([true, false])
    expect(round_trip([false, true], 1_000)).to eq([false, true])
    expect(round_trip(Array.new(2_000) { |i| (i * 7) % 3 == 0 }, 12_345))
      .to eq(Array.new(2_000) { |i| (i * 7) % 3 == 0 })
  end

  it "round-trips a byte stream coded MSB first at half probability" do
    bytes = "hello world, arithmetic coder"
    enc = described_class.new
    bytes.each_byte { |b| 8.times { |i| enc.encode_bit(32_768, (b >> (7 - i)) & 1 == 1) } }
    stream = enc.flush
    dec = decoder_class.new(stream)
    out = Array.new(bytes.bytesize) do
      8.times.inject(0) { |acc, i| acc | (dec.decode_bit(32_768) ? 1 << (7 - i) : 0) }
    end.pack("C*")
    expect(out).to eq(bytes)
  end

  it "pads the final byte and appends to an existing buffer" do
    enc = described_class.new
    enc.encode_bit(32_768, true)
    out = +"head".b
    expect(enc.flush(out)).to equal(out)
    expect(out.byteslice(0, 4)).to eq("head")
    expect(out.bytesize).to eq(4 + 1) # one emitted bit plus the end marker, byte-aligned
  end

  it "scales frequencies onto the probability scale with rounding and clamps" do
    scale = Omnizip::Algorithms::PPMd7::PROB_SCALE
    expect(Omnizip::Algorithms::PPMd7.scaled_prob(0, 0)).to eq(1)
    expect(Omnizip::Algorithms::PPMd7.scaled_prob(1, 2)).to eq(32_768)
    expect(Omnizip::Algorithms::PPMd7.scaled_prob(1, 3)).to eq((scale + 1) / 3)
    expect(Omnizip::Algorithms::PPMd7.scaled_prob(0, 10)).to eq(1)
    expect(Omnizip::Algorithms::PPMd7.scaled_prob(10, 10)).to eq(scale - 1)
  end
end
