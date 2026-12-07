# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "ZIP method 9 (Deflate64) interop" do
  let(:deflate64) { Omnizip::Formats::Zip::Constants::COMPRESSION_DEFLATE64 }

  def seven_zip_available?
    command_available?("7zz")
  end

  def run_7zz(*args)
    system("7zz", *args, out: File::NULL, err: File::NULL)
  end

  def write_zip(path, files)
    writer = Omnizip::Formats::Zip::Writer.new(path)
    files.each { |name, data| writer.add_data(name, data) }
    writer.write(compression_method: deflate64)
  end

  def read_entries(path)
    reader = Omnizip::Formats::Zip::Reader.new(path)
    reader.entries.reject(&:directory?).to_h do |entry|
      [entry.filename, reader.read_entry(entry.filename)]
    end
  end

  def local_header(path)
    zip = File.binread(path)
    offset = zip.index("PK\x03\x04".b)
    fields = zip[offset + 4, 26].unpack("vvvvvVVVvv")
    {
      version_needed: fields[0],
      compression_method: fields[2],
    }
  end

  let(:shapes) do
    {
      "empty.txt" => "",
      "text.txt" => "Hello Deflate64! " * 500,
      "run.txt" => "A" * 100_000,
      "repeat.bin" => Random.new(20).bytes(40_000) * 2,
    }
  end

  describe "Omnizip writer -> Omnizip reader" do
    it "round-trips every content shape with method 9" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        path = File.join(dir, "ours.zip")
        write_zip(path, shapes)

        expect(read_entries(path)).to eq(shapes)
      end
    end

    it "records method 9 and version 2.1 in the local header" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        path = File.join(dir, "ours.zip")
        write_zip(path, "a.txt" => "compress me")

        header = local_header(path)
        expect(header[:compression_method]).to eq(9)
        expect(header[:version_needed]).to eq(21)
      end
    end

    it "streams a method-9 entry through the whole-entry fallback" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        path = File.join(dir, "ours.zip")
        original = "stream me " * 10_000
        write_zip(path, "stream.txt" => original)

        reader = Omnizip::Formats::Zip::Reader.new(path)
        chunks = []
        reader.read_entry_stream("stream.txt") { |chunk| chunks << chunk }

        expect(chunks.join).to eq(original)
      end
    end
  end

  describe "rubyzip-compatible OutputStream" do
    it "writes a method-9 entry readable by the native reader" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        path = File.join(dir, "compat.zip")
        original = "compat " * 5000
        Omnizip::Zip::OutputStream.open(path) do |stream|
          stream.put_next_entry("compat.txt", compression: :deflate64)
          stream.write(original)
        end

        expect(read_entries(path)).to eq("compat.txt" => original)
        expect(local_header(path)[:compression_method]).to eq(9)
      end
    end
  end

  describe "live 7-Zip interop" do
    before do
      skip "7zz (official 7-Zip) not available" unless seven_zip_available?
    end

    it "produces method-9 entries that 7zz extracts byte-identically" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        path = File.join(dir, "ours.zip")
        write_zip(path, shapes)
        outdir = File.join(dir, "extracted")

        expect(run_7zz("x", "-o#{outdir}", path)).to be(true)
        shapes.each do |name, data|
          expect(File.binread(File.join(outdir, name))).to eq(data),
                                                           "7zz mismatch for #{name}"
        end
      end
    end

    it "reads a 7zz-written method-9 archive byte-identically" do
      Dir.mktmpdir("omnizip_zip_d64") do |dir|
        files = shapes.merge(
          "multi_block.bin" => Random.new(21).bytes(60_000) * 45,
        )
        files.each { |name, data| File.binwrite(File.join(dir, name), data) }
        path = File.join(dir, "seven.zip")

        expect(run_7zz("a", "-mm=Deflate64", "-tzip", path,
                       *files.keys.map { |name| File.join(dir, name) }))
          .to be(true)

        reader = Omnizip::Formats::Zip::Reader.new(path)
        multi = reader.entries.find { |entry| entry.filename == "multi_block.bin" }
        expect(multi.compression_method).to eq(9)
        expect(reader.read_entry(multi.filename)).to eq(files["multi_block.bin"])
        files.each do |name, data|
          expect(reader.read_entry(name)).to eq(data),
                                             "reader mismatch for #{name}"
        end
      end
    end
  end

  describe "algorithm dispatch" do
    it "uses the Deflate64 algorithm for method 9" do
      expect(Omnizip::AlgorithmRegistry.get(:deflate64))
        .to eq(Omnizip::Algorithms::Deflate64)
    end
  end
end
