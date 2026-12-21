# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "support/installshield_fixture_builder"

RSpec.describe Omnizip::Formats::Native do
  before do
    skip "the native extension is not built" unless described_class.available?
  end

  it "routes the LIT parser and directory through native models" do
    lit = Omnizip::Formats::LIT::Parser.new.parse(fixture_path("atudl_lit/bill.lit"))
    expect(lit.native_lit).not_to be_nil
    expect(lit.content_offset).to eq(9176)
    expect(lit.directory.num_chunks).to be > 0
    expect(lit.directory.entries.size).to eq(41)
    expect(lit.drm_level).to eq(1)
    expect(lit.sections.compact.map(&:name)).to eq(["EbEncryptDS", "EbEncryptOnlyDS"])
  end

  it "routes the CHM decompressor open and extraction" do
    dec = Omnizip::Formats::CHM::Decompressor.new
    header = dec.open(fixture_path("chm/imlib2_doc_v1x1x1_r1x0_20171019.chm"))
    expect(header.native_chm).not_to be_nil
    expect(header.sec0.offset).to be > 0
    file = header.find_file("/index.html")
    Dir.mktmpdir do |dir|
      out = File.join(dir, "index.html")
      dec.extract(file, out)
      expect(File.size(out)).to eq(38_719)
    end
    dec.close
  end

  it "routes the WinHelp and QuickHelp parsers" do
    winhelp = Omnizip::Formats::HLP::Parser.new.parse(fixture_path("masm32_hlp/SE.HLP"))
    expect(winhelp.native_hlp).not_to be_nil
    expect(winhelp.version).to eq(:winhelp4)
    expect(winhelp.internal_files.size).to eq(9)

    quickhelp = Omnizip::Formats::HLP::Parser.new.parse(fixture_path("LiunuxOS/CV.HLP"))
    expect(quickhelp).to be_a(Omnizip::Formats::Models::HLPHeader)
    expect(quickhelp.native_hlp).not_to be_nil
    expect(quickhelp.topics).not_to be_empty
  end

  it "routes InstallShield parsing and extraction" do
    Dir.mktmpdir do |dir|
      hdr = InstallShieldFixtureBuilder.build(
        dir,
        version: 5,
        directories: [""],
        files: [{ name: "a.txt", data: "hello", compression: :stored }],
      )
      dec = Omnizip::Formats::InstallShield::Decompressor.new
      cabinet = dec.open(hdr)
      expect(cabinet.native_cabinet).not_to be_nil
      out = File.join(dir, "out.txt")
      dec.extract_file(cabinet, cabinet.files.first, out)
      expect(File.binread(out)).to eq("hello")
    end
  end
end
