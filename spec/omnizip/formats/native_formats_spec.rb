# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "support/installshield_fixture_builder"

RSpec.describe Omnizip::Formats::Native do
  before do
    skip "the native extension is not built" unless described_class.available?
  end

  it "parses and extracts CHM" do
    data = File.binread(fixture_path("chm/imlib2_doc_v1x1x1_r1x0_20171019.chm"))
    chm = Omnizip::Formats::Native::Chm.parse(data)
    files = chm.files
    expect(files).not_to be_empty
    index = files.find { |f| f["name"] == "/index.html" }
    expect(index["size"]).to eq(38_719)
    expect(chm.extract("index.html").bytesize).to eq(38_719)
    expect(chm.extract("missing")).to be_nil
    expect(chm.extract_all.length).to eq(files.length)
    expect(chm.system_files).not_to be_empty
  end

  it "parses and extracts LIT" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.txt"), "hello lit")
      compressor = Omnizip::Formats::LIT::Compressor.new
      compressor.add_file(File.join(dir, "a.txt"), "a.txt")
      out = File.join(dir, "t.lit")
      compressor.generate(out)
      lit = Omnizip::Formats::Native::Lit.parse(File.binread(out))
      expect(lit.files(true).any? { |f| f["internal_name"] == "a.txt" }).to be true
      expect(lit.extract("a.txt")).to eq("hello lit")
      expect(lit.manifest).to be_an(Array)
    end

    fixture = File.binread(fixture_path("atudl_lit/bill.lit"))
    lit = Omnizip::Formats::Native::Lit.parse(fixture)
    expect(lit.sections.any? { |s| s["encrypted"] }).to be true
    expect { lit.extract("/data/bill2/content") }
      .to raise_error(RuntimeError, /DES-encrypted/)
  end

  it "lists and extracts WinHelp" do
    hlp = Omnizip::Formats::Native::Hlp.parse(
      File.binread(fixture_path("masm32_hlp/SE.HLP")),
    )
    expect(hlp.format_name).to eq("winhelp4")
    expect(hlp.files.length).to eq(9)
    expect(hlp.extract("|SYSTEM")).not_to be_nil
    expect(hlp.extract_all.length).to eq(9)
    expect(hlp.topic_count).to eq(0)
  end

  it "parses and extracts KWAJ, SZDD and OAB" do
    kwaj_data = File.binread(fixture_path("libmspack/kwajd/f00.kwj"))
    info = described_class.kwaj_parse(kwaj_data)
    expect(info["compression"]).to eq("None")
    expect(described_class.kwaj_extract(kwaj_data))
      .to eq(File.binread(fixture_path("libmspack/kwajd/f00")))

    Dir.mktmpdir do |dir|
      input = File.join(dir, "in.bin")
      out = File.join(dir, "out.szdd")
      payload = "SZDD native payload\n" * 10
      File.binwrite(input, payload)
      Omnizip::Formats::SZDD::Compressor.new.compress(input, out, missing_char: "t")
      data = File.binread(out)
      expect(described_class.szdd_parse(data)["format"]).to eq("normal")
      expect(described_class.szdd_parse(data)["missing_char"]).to eq("t".ord)
      expect(described_class.szdd_extract(data)).to eq(payload)
    end

    oab = File.binread(fixture_path("oab/test_simple.oab"))
    expect(described_class.oab_decompress_full(oab))
      .to eq("Hello, World! This is a test file.\n")
  end

  it "opens and extracts InstallShield cabinet sets" do
    Dir.mktmpdir do |dir|
      payload = "mszip payload " * 200
      hdr = InstallShieldFixtureBuilder.build(
        dir,
        version: 5,
        directories: ["Program Files"],
        files: [
          { name: "readme.txt", data: "readme", compression: :stored, directory: 0 },
          { name: "app.bin", data: payload, compression: :mszip, directory: 0 },
        ],
      )
      cab = Omnizip::Formats::Native::InstallShield.open(hdr)
      expect(cab.major_version).to eq(5)
      expect(cab.directories).to eq(["Program Files"])
      expect(cab.files.map { |f| f["name"] })
        .to eq(["Program Files\\readme.txt", "Program Files\\app.bin"])
      expect(cab.test_all[0..1]).to eq([2, 0])
      out = File.join(dir, "out")
      extracted, failed, failures = cab.extract_all(out)
      expect([extracted, failed, failures]).to eq([2, 0, []])
      expect(File.binread(File.join(out, "Program Files", "readme.txt")))
        .to eq("readme")
      expect(File.binread(File.join(out, "Program Files", "app.bin")))
        .to eq(payload)
    end
  end
end
