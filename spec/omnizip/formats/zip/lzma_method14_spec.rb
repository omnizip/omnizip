# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "ZIP method 14 (LZMA) interop" do
  let(:lzma) { Omnizip::Formats::Zip::Constants::COMPRESSION_LZMA }

  def seven_zip_available?
    command_available?("7zz")
  end

  def run_7zz(*args)
    system("7zz", *args, out: File::NULL, err: File::NULL)
  end

  def write_zip(path, files)
    writer = Omnizip::Formats::Zip::Writer.new(path)
    files.each { |name, data| writer.add_data(name, data) }
    writer.write(compression_method: lzma)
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
    { version_needed: fields[0], flags: fields[1], compression_method: fields[2] }
  end

  let(:shapes) do
    {
      "empty.txt" => "",
      "text.txt" => "Hello LZMA! " * 500,
      "run.txt" => "A" * 100_000,
      "repeat.bin" => Random.new(20).bytes(40_000) * 2,
    }
  end

  it "round-trips method 14 through the Ruby reader" do
    Dir.mktmpdir("omnizip_zip_lzma") do |dir|
      path = File.join(dir, "ours.zip")
      write_zip(path, shapes)
      expect(read_entries(path)).to eq(shapes)
      header = local_header(path)
      expect(header[:compression_method]).to eq(14)
      expect(header[:version_needed]).to eq(63)
      expect(header[:flags] & 0x0002).to eq(0x0002)
    end
  end

  it "writes the standard LZMA payload prefix" do
    Dir.mktmpdir("omnizip_zip_lzma") do |dir|
      path = File.join(dir, "ours.zip")
      write_zip(path, "a.txt" => "compress me")
      zip = File.binread(path)
      data_start = zip.index("PK\x03\x04".b) + 30 + "a.txt".bytesize
      payload = zip.byteslice(data_start, 9)
      expect(payload.byteslice(0, 2)).to eq("\x1a\x00".b)
      expect(payload.byteslice(2, 2).unpack1("v")).to eq(5)
      expect(payload.getbyte(4)).to eq(0x5D)
    end
  end

  it "writes method 14 through the rubyzip-compatible OutputStream" do
    Dir.mktmpdir("omnizip_zip_lzma") do |dir|
      path = File.join(dir, "stream.zip")
      original = "stream lzma payload " * 500
      Omnizip::Zip::OutputStream.open(path) do |stream|
        stream.put_next_entry("stream.txt", compression: :lzma)
        stream.write(original)
      end
      expect(read_entries(path)).to eq("stream.txt" => original)
      expect(local_header(path)[:compression_method]).to eq(14)
    end
  end

  context "with live 7-Zip" do
    before { skip "7zz not available" unless seven_zip_available? }

    it "produces method-14 entries that 7zz extracts byte-identically" do
      Dir.mktmpdir("omnizip_zip_lzma") do |dir|
        path = File.join(dir, "ours.zip")
        write_zip(path, shapes)
        outdir = File.join(dir, "extracted")
        expect(run_7zz("x", "-o#{outdir}", path)).to be(true)
        shapes.each do |name, data|
          expect(File.binread(File.join(outdir, name))).to eq(data)
        end
      end
    end

    it "reads a 7zz-written method-14 archive byte-identically" do
      Dir.mktmpdir("omnizip_zip_lzma") do |dir|
        files = shapes.merge("multi.bin" => Random.new(21).bytes(50_000) * 3)
        files.each { |name, data| File.binwrite(File.join(dir, name), data) }
        path = File.join(dir, "seven.zip")
        expect(run_7zz("a", "-tzip", "-mm=LZMA", path,
                       *files.keys.map { |name| File.join(dir, name) })).to be(true)
        reader = Omnizip::Formats::Zip::Reader.new(path)
        files.each { |name, data| expect(reader.read_entry(name)).to eq(data) }
      end
    end
  end
end
