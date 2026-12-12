# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Omnizip::Formats::Msi::Reader do
  let(:fixtures_dir) { "spec/fixtures/lessmsi/MsiInput" }
  let(:msi_path) { "#{fixtures_dir}/putty-0.68-installer.msi" }

  describe "#extract" do
    let(:nunit_path) { "#{fixtures_dir}/NUnit-2.5.2.9222.msi" }

    def logo_paths(reader, dir)
      entry = reader.files.find { |f| f.file_key == "_LOGO" }
      installed = File.join(dir, entry.path)
      [installed, File.join(File.dirname(installed), "_LOGO")]
    end

    it "links each file under its File-table key on request" do
      Dir.mktmpdir do |dir|
        reader = described_class.new(nunit_path)
        reader.open
        begin
          paths = reader.extract(dir, key_aliases: true)
          installed, key_alias = logo_paths(reader, dir)

          expect(File.binread(key_alias)).to eq(File.binread(installed))
          expect(paths).to include(installed)
        ensure
          reader.close
        end
      end
    end

    it "keeps the plain output to the installed names by default" do
      Dir.mktmpdir do |dir|
        reader = described_class.new(nunit_path)
        reader.open
        begin
          reader.extract(dir)
          _installed, key_alias = logo_paths(reader, dir)

          expect(File.exist?(key_alias)).to be(false)
        ensure
          reader.close
        end
      end
    end
  end

  describe "#initialize" do
    it "stores path" do
      reader = described_class.new(msi_path)
      expect(reader.path).to eq(msi_path)
    end
  end

  describe "#open" do
    it "opens and parses MSI" do
      reader = described_class.new(msi_path)
      reader.open

      begin
        expect(reader.ole).to be_a(Omnizip::Formats::Ole::Storage)
        expect(reader.string_pool).to be_a(Omnizip::Formats::Msi::StringPool)
        expect(reader.table_parser).to be_a(Omnizip::Formats::Msi::TableParser)
        expect(reader.directory_resolver).to be_a(Omnizip::Formats::Msi::DirectoryResolver)
        expect(reader.cab_extractor).to be_a(Omnizip::Formats::Msi::CabExtractor)
      ensure
        reader.close
      end
    end

    it "returns self" do
      reader = described_class.new(msi_path)
      result = reader.open
      expect(result).to eq(reader)
      reader.close
    end
  end

  describe "#close" do
    it "closes OLE storage" do
      reader = described_class.new(msi_path)
      reader.open
      reader.close

      expect(reader.ole).to be_nil
    end
  end

  describe "#entries" do
    it "returns array of Entry objects" do
      reader = described_class.new(msi_path)
      reader.open

      begin
        entries = reader.entries

        expect(entries).to be_an(Array)
        expect(entries.size).to be > 0
        expect(entries.first).to be_a(Omnizip::Formats::Msi::Entry)
      ensure
        reader.close
      end
    end

    it "caches entries" do
      reader = described_class.new(msi_path)
      reader.open

      begin
        entries1 = reader.entries
        entries2 = reader.entries

        expect(entries1).to eq(entries2)
      ensure
        reader.close
      end
    end
  end

  describe "#files" do
    it "returns array of file paths" do
      reader = described_class.new(msi_path)
      reader.open

      begin
        files = reader.files

        expect(files).to be_an(Array)
        expect(files.size).to be > 0
        expect(files.first).to be_a(Omnizip::Formats::Msi::Entry)
        expect(files.first.path).to include("SourceDir")
      ensure
        reader.close
      end
    end
  end

  describe "#info" do
    it "returns package info hash" do
      reader = described_class.new(msi_path)
      reader.open

      begin
        info = reader.info

        expect(info).to be_a(Hash)
        expect(info[:path]).to eq(msi_path)
        expect(info[:file_count]).to be_an(Integer)
        expect(info[:tables]).to be_an(Array)
      ensure
        reader.close
      end
    end
  end

  describe "engine tier" do
    # The Rust MSI surface (ozip_msi_*): install paths and whole-package
    # extraction. Skipped without a cdylib carrying the symbols.
    let(:library) { Omnizip::Implementations::Rust::Library }

    def msi_surface?
      (lib = library.instance) && lib.respond_to?(:supports_msi?) && lib.supports_msi?
    end

    def relative_files(base)
      files = Dir.glob(File.join(base, "**", "*")).select { |f| File.file?(f) }
      files.map { |f| f.delete_prefix(base).delete_prefix("/") }.sort
    end

    it "lists install paths on the tier" do
      skip "omnizip-ffi cdylib without the MSI surface" unless msi_surface?

      ruby_reader = Omnizip::Formats::Msi::Reader.new(msi_path).open
      paths = Omnizip::Backends.msi_entry_paths(msi_path)
      expect(paths.size).to eq(ruby_reader.files.size)
      expect(paths.first).to eq(ruby_reader.files.first.path)
    ensure
      ruby_reader&.close
    end

    it "extracts tree-identical to the pure-Ruby flow", :msi_tier_parity do
      skip "omnizip-ffi cdylib without the MSI surface" unless msi_surface?

      Dir.mktmpdir do |tier_dir|
        Dir.mktmpdir do |ruby_dir|
          Omnizip::Formats::Msi::Reader.new(msi_path).open.extract(tier_dir)
          ENV["OMNIZIP_NO_RUST"] = "1"
          begin
            Omnizip::Formats::Msi::Reader.new(msi_path).open.extract(ruby_dir)
          ensure
            ENV.delete("OMNIZIP_NO_RUST")
          end

          expect(relative_files(tier_dir)).to eq(relative_files(ruby_dir))
          relative_files(tier_dir).each do |name|
            expect(File.binread(File.join(tier_dir, name)))
              .to eq(File.binread(File.join(ruby_dir, name)))
          end
        end
      end
    end
  end
end
