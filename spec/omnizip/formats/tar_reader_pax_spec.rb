# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe Omnizip::Formats::Tar::Reader, "pax and GNU long headers" do
  let(:work_dir) { Dir.mktmpdir("omnizip-tar-pax") }

  after { FileUtils.rm_rf(work_dir) }

  def pax_record(key, value)
    body = " #{key}=#{value}\n"
    len = body.bytesize + 1
    len = "#{len}#{body}".bytesize until "#{len}#{body}".bytesize == len
    "#{len}#{body}"
  end

  def tar_header(name, typeflag, size: 0, linkname: "")
    h = (+"\0" * 512).b
    h[0, name.bytesize] = name.b
    h[100, 8] = "0000755\0"
    h[108, 8] = "0000000\0"
    h[116, 8] = "0000000\0"
    h[124, 12] = format("%011o\0", size)
    h[136, 12] = "00000000000\0"
    h[148, 8] = "        "
    h[156] = typeflag
    h[157, linkname.bytesize] = linkname.b unless linkname.empty?
    h[257, 5] = "ustar"
    h[263, 2] = "00"
    h[148, 8] = format("%06o\0 ", h.bytes.sum)
    h
  end

  def block(data)
    rem = data.bytesize % 512
    rem.zero? ? data : data + ("\0" * (512 - rem))
  end

  def read_entries(bytes)
    path = File.join(work_dir, "test.tar")
    File.binwrite(path, bytes)
    described_class.new(path).read.entries
  end

  it "applies pax path and linkpath to the next entry and lists no header entry" do
    path = "pax/#{'p' * 120}"
    link = "pax/#{'l' * 120}"
    records = pax_record("path", path) + pax_record("linkpath", link)
    bytes = tar_header("pax", "x", size: records.bytesize) + block(records) +
      tar_header("placeholder", "2", linkname: "short") + ("\0" * 1024)

    entries = read_entries(bytes)
    expect(entries.length).to eq(1)
    expect(entries.first.name).to eq(path)
    expect(entries.first.linkname).to eq(link)
    expect(entries.first).to be_symlink
  end

  it "reads GNU long names and lets a pax path override them" do
    gnu_name = "gnu/#{'g' * 130}"
    body = "#{gnu_name}\0"
    base = tar_header("././@LongLink", "L", size: body.bytesize) + block(body)

    entries = read_entries(
      base + tar_header("truncated", "0", size: 5) + block("hello") +
        ("\0" * 1024),
    )
    expect(entries.map(&:name)).to eq([gnu_name])
    expect(entries.first.data).to eq("hello")

    pax_path = "pax/override/#{'o' * 100}"
    pax_body = pax_record("path", pax_path)
    entries = read_entries(
      base + tar_header("pax", "x", size: pax_body.bytesize) + block(pax_body) +
        tar_header("truncated", "0", size: 0) + ("\0" * 1024),
    )
    expect(entries.map(&:name)).to eq([pax_path])
  end

  it "skips global extended headers" do
    global = pax_record("comment", "ignored")
    bytes = tar_header("global", "g", size: global.bytesize) + block(global) +
      tar_header("file.txt", "0", size: 0) + ("\0" * 1024)

    expect(read_entries(bytes).map(&:name)).to eq(["file.txt"])
  end
end
