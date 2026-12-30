# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "Omnizip::Formats native tools" do
  let(:cab_fixture) { fixture_path("libmspack", "cabd", "normal_2files_1folder.cab") }
  let(:chm_fixture) { fixture_path("chm", "imlib2_doc_v1x1x1_r1x0_20171019.chm") }

  before do
    skip "the native extension is not built" unless Omnizip::Formats::Native.available?
  end

  describe Omnizip::Formats::Validator do
    it "validates a CAB through the native tier" do
      report = described_class.new(cab_fixture, level: :standard).validate
      expect(report).to be_a(Omnizip::Formats::ValidationReport)
      expect(report.valid?).to be(true)
      expect(report.format).to eq(:cab)
      expect(report.level).to eq(:standard)
      expect(report.errors).to be_empty
    end

    it "validates a CHM through the native tier" do
      report = described_class.new(chm_fixture, level: :quick).validate
      expect(report.valid?).to be(true)
      expect(report.format).to eq(:chm)
    end

    it "reports an error for a non-existent file" do
      report = described_class.new("/tmp/nonexistent.cab", level: :quick).validate
      expect(report.valid?).to be(false)
      expect(report.has_errors?).to be(true)
    end
  end

  describe Omnizip::Formats::Repairer do
    it "salvages a valid cabinet through the native tier" do
      Dir.mktmpdir do |dir|
        report = described_class.new(cab_fixture).salvage(output_dir: dir)
        expect(report).to be_a(Omnizip::Formats::SalvageReport)
        expect(report.salvaged_files).not_to be_empty
        expect(report.stats[:recovered]).to eq(report.salvaged_files.length)
        report.salvaged_files.each do |name|
          expect(File.exist?(File.join(dir, name))).to be(true)
        end
      end
    end

    it "repairs a valid cabinet through the native tier" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "repaired.cab")
        report = described_class.new(cab_fixture).repair(output: output)
        expect(report).to be_a(Omnizip::Formats::RepairReport)
        expect(report.success?).to be(true)
        expect(File.exist?(output)).to be(true)
        expect(report.stats[:recovered]).to be > 0
      end
    end
  end

  describe Omnizip::Formats::Modifier do
    it "saves a modified cabinet through the native tier" do
      Dir.mktmpdir do |dir|
        output = File.join(dir, "modified.cab")
        modifier = described_class.new(cab_fixture)
        modifier.add_file("added.txt", data: "new content")
        report = modifier.save(output: output)
        expect(report).to be_a(Omnizip::Formats::ModificationReport)
        expect(report.success?).to be(true)
        expect(report.added).to eq(1)
        cabinet = Omnizip::Formats::CAB::Decompressor.new.open(output)
        expect(cabinet.files.map(&:filename)).to include("added.txt")
      end
    end
  end
end
