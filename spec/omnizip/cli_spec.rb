# frozen_string_literal: true

require "spec_helper"
require "omnizip/cli"
require "fileutils"
require "tmpdir"

RSpec.describe Omnizip::Cli do
  it "boots (the executable calls Omnizip::Cli.start)" do
    expect(described_class).to be < Thor
    expect(described_class).to respond_to(:start)
  end

  it "round-trips the documented compress/decompress commands" do
    Dir.mktmpdir("omnizip-cli") do |dir|
      input = File.join(dir, "input.txt")
      File.binwrite(input, "documented CLI round-trip\n" * 500)

      compressed = File.join(dir, "output.lzma")
      described_class.start(["compress", input, compressed, "--level", "9"])
      expect(File.binread(compressed, 2)).not_to eq("PK")

      restored = File.join(dir, "restored.txt")
      described_class.start(["decompress", compressed, restored])
      expect(File.binread(restored)).to eq(File.binread(input))
    end
  end

  it "writes a real LZMA_Alone container from the CLI" do
    Dir.mktmpdir("omnizip-cli") do |dir|
      input = File.join(dir, "input.txt")
      File.binwrite(input, "lzma container check\n" * 300)

      compressed = File.join(dir, "output.lzma")
      described_class.start(["compress", input, compressed])

      header = File.binread(compressed, 13)
      expect(header.getbyte(0)).to eq((((2 * 5) + 0) * 9) + 3)
    end
  end

  it "creates a store-only .pkg from archive create --xar-compression store" do
    require "zlib"

    Dir.mktmpdir("omnizip-cli") do |dir|
      input = File.join(dir, "Distribution")
      File.binwrite(input, "distribution payload\n" * 50)
      out = File.join(dir, "installer.pkg")

      described_class.start(
        ["archive", "create", out, input, "--xar-compression", "store"],
      )

      bytes = File.binread(out)
      expect(bytes[0, 4]).to eq("xar!")
      header_size = bytes[4, 2].unpack1("n")
      toc = Zlib::Inflate.inflate(bytes[header_size, bytes[8, 8].unpack1("Q>")])
      expect(toc).to match(/application\/octet-stream/)
      expect(toc).not_to include("application/x-gzip")
      expect(Omnizip::Formats::Xar.list(out).map(&:name)).to eq(["Distribution"])
    end
  end

  describe "help flags on subcommands" do
    it "documents --xar-compression on archive create" do
      expect do
        described_class.start(["archive", "create", "--help"])
      end.to output(/--xar-compression/).to_stdout
    end

    {
      ["--help"] => "Commands",
      ["help"] => "Commands",
      ["compress", "--help"] => "compress INPUT OUTPUT",
      ["version", "-h"] => "Usage",
      ["archive", "--help"] => "archive create",
      ["archive", "create", "--help"] => "archive create OUTPUT INPUT",
      ["archive", "extract", "-h"] => "archive extract",
      ["profile", "show", "--help"] => "profile show PROFILE",
      ["convert", "-h"] => "Usage",
    }.each do |args, expected|
      it "prints help for: omnizip #{args.join(' ')}" do
        expect do
          described_class.start(args)
        end.to output(/#{Regexp.escape(expected)}/).to_stdout
      end
    end
  end
end
