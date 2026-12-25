# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd7::Context do
  it "starts empty with the initial escape frequency" do
    node = described_class.new
    expect(node.freqs).to be_empty
    expect(node.total).to eq(0)
    expect(node.escape_freq).to eq(Omnizip::Algorithms::PPMd7::Constants::INIT_ESCAPE_FREQ)
    expect(node.suffix).to eq(described_class::NULL)
  end

  it "records observations in insertion order and finds them back" do
    node = described_class.new
    node.add_observation(65)
    node.add_observation(66)
    node.add_observation(65)

    expect(node.freqs.map(&:symbol)).to eq([65, 66])
    expect(node.freqs.map(&:freq)).to eq([2, 1])
    expect(node.total).to eq(3)
    expect(node.find_symbol(66)).to eq([1, 1])
    expect(node.find_symbol(67)).to be_nil
    expect(node.num_symbols).to eq(2)
  end

  it "caps a symbol's frequency at u16 and the symbol list at the alphabet" do
    node = described_class.new
    70_000.times { node.add_observation(65) }
    expect(node.freqs.first.freq).to be <= Omnizip::Algorithms::PPMd7::Constants::MAX_FREQ_STAT

    full = described_class.new
    300.times { |i| full.add_observation(i % 256) }
    expect(full.num_symbols).to eq(256)
  end

  it "rescales to half (minimum 1) when the total reaches the threshold" do
    node = described_class.new
    node.escape_freq = 9
    3.times { node.add_observation(65) }
    node.add_observation(66)
    expect(node.total).to eq(4)
    expect(node.freqs.map(&:freq)).to eq([3, 1])

    node.rescale
    expect(node.freqs.map(&:freq)).to eq([1, 1])
    expect(node.total).to eq(2)
    expect(node.escape_freq).to eq(4)
  end

  it "links child contexts by byte" do
    node = described_class.new
    expect(node.child(7)).to eq(described_class::NULL)
    node.children << [7, 42]
    expect(node.child(7)).to eq(42)
    expect(node.child(8)).to eq(described_class::NULL)
  end
end
