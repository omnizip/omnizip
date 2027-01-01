# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tmpdir"
require "fileutils"

# A real StringIO that refuses length-less reads, proving the pipe
# streaming paths always read fixed-size chunks.
class WholeReadForbiddenIO < StringIO
  def read(length = nil, *args)
    raise IOError, "whole-stream read is forbidden" if length.nil?

    super
  end
end

RSpec.describe Omnizip::Streaming do
  def executable_tool(name)
    ENV["PATH"].to_s.split(File::PATH_SEPARATOR)
      .map { |dir| File.join(dir, name) }
      .find { |path| File.executable?(path) }
  end

  def payload
    @payload ||= (0...(64 * 1024)).map { |i| (i * 31 % 256).chr }.join.b
  end

  around do |example|
    Dir.mktmpdir("omnizip_streaming_spec") do |dir|
      @dir = dir
      example.run
    end
  end

  attr_reader :dir

  describe ".compress_file / .decompress_file" do
    let(:source) do
      File.join(dir, "source.bin").tap { |path| File.binwrite(path, payload) }
    end

    it "streams ZIP file-to-file and extracts the first entry" do
      archive = File.join(dir, "out.zip")
      described_class.compress_file(source, archive)

      restored = File.join(dir, "restored.bin")
      described_class.decompress_file(archive, restored)

      expect(File.binread(restored)).to eq(payload)
      unzip = executable_tool("unzip")
      if unzip
        expect(system(unzip, "-t", archive, out: File::NULL, err: File::NULL))
          .to be true
      end
    end

    it "streams TAR file-to-file" do
      archive = File.join(dir, "out.tar")
      described_class.compress_file(source, archive, format: :tar)

      expect(File.binread(archive).byteslice(257, 5)).to eq("ustar")
      tar = executable_tool("tar")
      if tar
        expect(system(tar, "-tf", archive, out: File::NULL, err: File::NULL))
          .to be true
      end

      restored = File.join(dir, "restored.tar.bin")
      described_class.decompress_file(archive, restored)
      expect(File.binread(restored)).to eq(payload)
    end

    it "streams 7z file-to-file and passes the reference reader" do
      archive = File.join(dir, "out.7z")
      described_class.compress_file(source, archive, format: :seven_zip)

      expect(File.binread(archive).byteslice(0, 6))
        .to eq("7z\xBC\xAF\x27\x1C".b)
      seven_zip = executable_tool("7zz")
      if seven_zip
        expect(system(seven_zip, "t", archive,
                      out: File::NULL, err: File::NULL)).to be true
      end

      restored = File.join(dir, "restored.7z.bin")
      described_class.decompress_file(archive, restored)
      expect(File.binread(restored)).to eq(payload)
    end

    it "decompresses a single-file gzip stream to a file" do
      gz = File.join(dir, "source.bin.gz")
      Omnizip.compress_file(source, gz)
      restored = File.join(dir, "restored.gz.bin")

      described_class.decompress_file(gz, restored)

      expect(File.binread(restored)).to eq(payload)
    end
  end

  describe ".extract_archive" do
    let(:source) do
      File.join(dir, "source.bin").tap { |path| File.binwrite(path, payload) }
    end

    it "extracts a ZIP archive to a directory" do
      archive = File.join(dir, "out.zip")
      described_class.compress_file(source, archive)
      output = File.join(dir, "extracted")

      paths = described_class.extract_archive(archive, output)

      expect(paths).to eq([File.join(output, "source.bin")])
      expect(File.binread(File.join(output, "source.bin"))).to eq(payload)
    end

    it "extracts a TAR archive to a directory" do
      archive = File.join(dir, "out.tar")
      described_class.compress_file(source, archive, format: :tar)
      output = File.join(dir, "extracted")

      paths = described_class.extract_archive(archive, output)

      expect(paths).to eq([File.join(output, "source.bin")])
      expect(File.binread(File.join(output, "source.bin"))).to eq(payload)
    end

    it "extracts a 7z archive to a directory" do
      archive = File.join(dir, "out.7z")
      described_class.compress_file(source, archive, format: :seven_zip)
      output = File.join(dir, "extracted")

      paths = described_class.extract_archive(archive, output)

      expect(paths).to eq([File.join(output, "source.bin")])
      expect(File.binread(File.join(output, "source.bin"))).to eq(payload)
    end
  end

  describe ".compress_directory" do
    let(:tree) do
      File.join(dir, "tree").tap do |root|
        FileUtils.mkdir_p(File.join(root, "sub"))
        File.binwrite(File.join(root, "a.txt"), "alpha")
        File.binwrite(File.join(root, "sub", "b.bin"), payload)
      end
    end

    it "streams a directory into ZIP with nested paths" do
      archive = File.join(dir, "tree.zip")
      described_class.compress_directory(tree, archive)
      output = File.join(dir, "zip_out")

      paths = described_class.extract_archive(archive, output)

      expect(paths).to contain_exactly(
        File.join(output, "a.txt"),
        File.join(output, "sub", "b.bin"),
      )
      expect(File.binread(File.join(output, "sub", "b.bin"))).to eq(payload)
    end

    it "streams a directory into TAR with nested paths" do
      archive = File.join(dir, "tree.tar")
      described_class.compress_directory(tree, archive)
      output = File.join(dir, "tar_out")

      paths = described_class.extract_archive(archive, output)

      expect(paths).to contain_exactly(
        File.join(output, "a.txt"),
        File.join(output, "sub", "b.bin"),
      )
      expect(File.binread(File.join(output, "a.txt"))).to eq("alpha")
    end
  end

  describe "chunked versus whole-file parity" do
    it "produces equivalent ZIP archives for small and large read chunks" do
      source = File.join(dir, "chunked.bin")
      File.binwrite(source, payload)
      small = File.join(dir, "small.zip")
      large = File.join(dir, "large.zip")

      described_class.compress_file(source, small)
      File.open(source, "rb") do |input|
        File.open(large, "wb") do |output|
          Omnizip::Pipe.compress(input, output, format: :zip,
                                 entry_name: "chunked.bin",
                                 chunk_size: 1024)
        end
      end
      restored_small = File.join(dir, "small.out")
      restored_large = File.join(dir, "large.out")
      described_class.decompress_file(small, restored_small)
      described_class.decompress_file(large, restored_large)

      expect(File.binread(restored_small)).to eq(payload)
      expect(File.binread(restored_large)).to eq(payload)
    end

    it "round-trips 7z with a non-default chunk size" do
      out = StringIO.new("".b)
      Omnizip::Pipe.compress(WholeReadForbiddenIO.new(payload), out,
                             format: :seven_zip, entry_name: "data.bin",
                             chunk_size: 997)
      out.rewind
      restored = WholeReadForbiddenIO.new("".b)
      Omnizip::Pipe.decompress(out, output: restored, chunk_size: 513)

      expect(restored.string).to eq(payload)
    end
  end

  describe "bounded-memory chunked reads" do
    it "never performs a whole-stream read in pipe compress/decompress" do
      out = StringIO.new("".b)
      Omnizip::Pipe.compress(WholeReadForbiddenIO.new(payload), out,
                             format: :zip, entry_name: "data.bin",
                             chunk_size: 4096)
      out.rewind
      restored = WholeReadForbiddenIO.new("".b)
      Omnizip::Pipe.decompress(out, output: restored, chunk_size: 4096)

      expect(restored.string).to eq(payload)
    end

    it "streams a multi-megabyte file through ZIP and TAR" do
      large = ("0123456789abcdef" * 4096 * 32).b # 2 MiB
      source = File.join(dir, "large.bin")
      File.binwrite(source, large)

      %i[zip tar].each do |format|
        archive = File.join(dir, "large.#{format}")
        described_class.compress_file(source, archive, format: format)
        output = File.join(dir, "large_#{format}_out")
        described_class.extract_archive(archive, output)

        expect(File.binread(File.join(output, "large.bin"))).to eq(large)
      end
    end
  end

  describe "Omnizip convenience opt-in switches" do
    let(:source) do
      File.join(dir, "convenience.bin").tap do |path|
        File.binwrite(path, "convenience payload")
      end
    end

    it "routes compress_file/extract_archive with streaming: true" do
      archive = File.join(dir, "convenience.zip")
      Omnizip.compress_file(source, archive, streaming: true)
      output = File.join(dir, "convenience_out")

      paths = Omnizip.extract_archive(archive, output, streaming: true)

      expect(paths).to eq([File.join(output, "convenience.bin")])
      expect(File.read(File.join(output, "convenience.bin")))
        .to eq("convenience payload")
    end

    it "routes decompress_file with streaming: true" do
      gz = File.join(dir, "convenience.bin.gz")
      Omnizip.compress_file(source, gz)
      restored = File.join(dir, "convenience_restored.bin")

      Omnizip.decompress_file(gz, restored, streaming: true)

      expect(File.read(restored)).to eq("convenience payload")
    end
  end
end
