# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd7::SymbolState do
  it "pairs a symbol with its frequency" do
    state = described_class.new(65, 3)
    expect(state.symbol).to eq(65)
    expect(state.freq).to eq(3)
  end

  it "exposes a mutable frequency for in-place updates" do
    state = described_class.new(66, 1)
    state.freq += 1
    expect(state.freq).to eq(2)
  end
end
