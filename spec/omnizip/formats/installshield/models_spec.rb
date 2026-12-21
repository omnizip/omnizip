# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "../support/installshield_fixture_builder"

RSpec.describe Omnizip::Formats::Models::InstallShieldCabinet do
  let(:dir) { Dir.mktmpdir("installshield-models") }

  after { FileUtils.remove_entry(dir) }

  describe "#volume_prefix" do
    it "strips the volume number and extension from data1.hdr" do
      expect(described_class.new("/tmp/set/data1.hdr").volume_prefix).to eq("data")
    end

    it "uses the base name when there is no digit" do
      expect(described_class.new("/tmp/set/setup.hdr").volume_prefix).to eq("setup")
    end
  end

  describe "#volume_path" do
    it "resolves an existing volume" do
      header = InstallShieldFixtureBuilder.build(
        dir,
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      cabinet = described_class.new(header)

      expect(cabinet.volume_path(1)).to eq(File.join(dir, "data1.cab"))
      expect(cabinet.volume_exists?(1)).to be(true)
      expect(cabinet.volume_exists?(2)).to be(false)
      expect(cabinet.volume_count).to eq(1)
    end

    it "resolves a volume whose case differs from the expected name" do
      header = InstallShieldFixtureBuilder.build(
        dir,
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      File.rename(File.join(dir, "data1.cab"), File.join(dir, "DATA1.CAB"))
      cabinet = described_class.new(header)

      # On a case-insensitive file system the expected path already resolves;
      # on a case-sensitive one the reader falls back to a directory scan.
      expect(File.exist?(cabinet.volume_path(1))).to be(true)
    end

    it "raises an IO error for a missing volume" do
      cabinet = described_class.new(File.join(dir, "data1.hdr"))

      expect { cabinet.volume_path(1) }
        .to raise_error(Omnizip::Formats::IOError, /volume not found/)
    end
  end

  describe "#to_s" do
    it "summarizes the cabinet" do
      header = InstallShieldFixtureBuilder.build(
        dir,
        version: 5,
        directories: [""],
        files: [{ name: "a.bin", data: "a", compression: :stored }],
      )
      cabinet = Omnizip::Formats::InstallShield::Parser.new.parse(header)

      expect(cabinet.to_s).to eq("#{header} (version 5, 0 components, 0 file groups, 1 files)")
    end
  end
end
