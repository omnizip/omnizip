# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Formats::InstallShield::Compression do
  describe ".name" do
    it "names the supported types" do
      expect(described_class.name(described_class::STORED)).to eq("stored")
      expect(described_class.name(described_class::MSZIP)).to eq("mszip")
      expect(described_class.name(described_class::LZX)).to eq("lzx")
    end

    it "names unknown types" do
      expect(described_class.name(99)).to eq("unknown")
    end
  end

  describe ".coerce" do
    it "passes known integer types through" do
      expect(described_class.coerce(described_class::MSZIP)).to eq(described_class::MSZIP)
    end

    it "converts symbolic and string names" do
      expect(described_class.coerce(:stored)).to eq(described_class::STORED)
      expect(described_class.coerce("MSZIP")).to eq(described_class::MSZIP)
      expect(described_class.coerce(:deflate)).to eq(described_class::MSZIP)
      expect(described_class.coerce(:lzx)).to eq(described_class::LZX)
    end

    it "rejects unknown types" do
      expect { described_class.coerce(:quantum) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /compression type/)
    end
  end

  describe ".validate!" do
    it "returns a known type" do
      expect(described_class.validate!(described_class::LZX)).to eq(described_class::LZX)
    end

    it "rejects an unknown type" do
      expect { described_class.validate!(3) }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /compression type/)
    end
  end
end
