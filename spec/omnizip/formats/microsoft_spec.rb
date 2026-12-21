# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Omnizip::Formats do
  it "has a version number" do
    expect(Omnizip::Formats::VERSION).not_to be_nil
  end

  describe ".open" do
    let(:cab_fixture) do
      File.expand_path("fixtures/cabextract/case-utf8.cab", __dir__)
    end

    it "parses a CAB archive through auto-detection" do
      archive = described_class.open(cab_fixture)

      expect(archive).to be_a(Omnizip::Formats::Models::Cabinet)
      expect(archive.files).not_to be_empty
    end
  end

  describe ".extract" do
    let(:cab_fixture) do
      File.expand_path("fixtures/cabextract/case-utf8.cab", __dir__)
    end

    it "extracts a CAB archive through auto-detection" do
      Dir.mktmpdir do |dir|
        stats = described_class.extract(cab_fixture, dir)
        files = Dir.glob("#{dir}/**/*").select { |f| File.file?(f) }

        expect(stats[:extracted]).to be_positive
        expect(files).not_to be_empty
      end
    end
  end

  describe ".verbose" do
    it "defaults to false" do
      expect(described_class.verbose).to be false
    end

    it "can be set to true" do
      described_class.verbose = true
      expect(described_class.verbose).to be true
      described_class.verbose = false
    end
  end

  describe ".default_buffer_size" do
    it "defaults to 64KB for better I/O performance" do
      expect(described_class.default_buffer_size).to eq(65_536)
    end
  end
end
