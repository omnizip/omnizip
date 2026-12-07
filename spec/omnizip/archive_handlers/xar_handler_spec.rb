# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "zlib"
require "omnizip/implementations/rust"

# XAR creation through the archive facade: the STORE option must work
# on the pure-Ruby writer, ride the Rust writer when the loaded cdylib
# has the writer symbols, and fall back to the Ruby writer on an older
# cdylib — never silently produce a compressed archive.
RSpec.describe Omnizip::ArchiveHandlers::XarHandler do
  let(:library) { Omnizip::Implementations::Rust::Library }
  let(:handler) { described_class.new }

  def toc_xml(path)
    bytes = File.binread(path)
    header_size = bytes[4, 2].unpack1("n")
    compressed_size = bytes[8, 8].unpack1("Q>")
    Zlib::Inflate.inflate(bytes[header_size, compressed_size])
  end

  # Temporarily override the tier environment and rebuild the cached
  # binding; the real resolver runs, no test doubles.
  def with_env(vars)
    saved = vars.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    vars.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    library.forget!
    yield
  ensure
    saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    library.forget!
  end

  def build_tree(dir)
    File.write(File.join(dir, "Distribution"), "distribution\n" * 80)
    File.write(File.join(dir, "PackageInfo"), "<pkg-info/>\n")
    FileUtils.mkdir_p(File.join(dir, "Scripts"))
    File.write(File.join(dir, "Scripts", "postinstall"), "#!/bin/sh\nexit 0\n")
  end

  def create_pkg(path, dir)
    Omnizip::Archive.create(path, compression: :store) do |archive|
      archive.add_file(File.join(dir, "Distribution"))
      archive.add_file(File.join(dir, "PackageInfo"))
      archive.add_directory(File.join(dir, "Scripts"))
    end
  end

  it "stores entries through the pure-Ruby writer under OMNIZIP_NO_RUST=1" do
    Dir.mktmpdir("xar-handler") do |dir|
      src = File.join(dir, "src")
      FileUtils.mkdir_p(src)
      build_tree(src)
      out = File.join(dir, "installer.pkg")

      with_env("OMNIZIP_NO_RUST" => "1") do
        expect(Omnizip::Backends.archive_write_xar([])).to be_nil
        create_pkg(out, src)
      end

      toc = toc_xml(out)
      expect(toc).to include("application/octet-stream")
      expect(toc).not_to include("application/x-gzip")
      # <ctime> only exists in the Ruby writer's entry output; its
      # presence proves the fallback writer produced this archive.
      expect(toc).to include("<ctime>")

      expect(handler.read_entry(out, "Distribution"))
        .to eq(File.binread(File.join(src, "Distribution")))
      expect(handler.list(out)).to contain_exactly(
        "Distribution",
        "PackageInfo",
        "Scripts",
        "Scripts/postinstall",
      )
    end
  end

  it "routes STORE creation through the Rust writer when the cdylib supports it" do
    skip "cdylib has no XAR writer symbols" unless library.supports_xar_store?

    Dir.mktmpdir("xar-handler") do |dir|
      src = File.join(dir, "src")
      FileUtils.mkdir_p(src)
      build_tree(src)
      out = File.join(dir, "installer.pkg")

      # The tier surface itself returns bytes for a staged entry list.
      rust_bytes = Omnizip::Backends.archive_write_xar(
        [Omnizip::Implementations::Rust::Archive::XarEntry.new(
          name: "Distribution",
          kind: :file,
          data: File.binread(File.join(src, "Distribution")),
        )],
      )
      expect(rust_bytes).not_to be_nil
      expect(rust_bytes[0, 4]).to eq("xar!")

      create_pkg(out, src)

      toc = toc_xml(out)
      expect(toc).to include("application/octet-stream")
      expect(toc).not_to include("application/x-gzip")
      # The Rust TOC has no <ctime>, and its modes carry no leading
      # zero — the Ruby writer emits both.
      expect(toc).not_to include("<ctime>")
      expect(toc).to include("<mode>644</mode>")

      expect(handler.read_entry(out, "Distribution"))
        .to eq(File.binread(File.join(src, "Distribution")))
      expect(handler.list(out)).to contain_exactly(
        "Distribution",
        "PackageInfo",
        "Scripts",
        "Scripts/postinstall",
      )

      if command_available?("xar")
        expect(system("xar", "-t", "-f", out,
                      out: File::NULL, err: File::NULL)).to be(true)
      end
    end
  end

  it "falls back to the Ruby writer on a cdylib without the writer symbols" do
    old_dylib = ENV.fetch("OMNIZIP_OLD_FFI_DYLIB", nil)
    skip "set OMNIZIP_OLD_FFI_DYLIB to a pre-writer cdylib to run" if
      old_dylib.nil? || !File.file?(old_dylib)

    Dir.mktmpdir("xar-handler") do |dir|
      src = File.join(dir, "src")
      FileUtils.mkdir_p(src)
      build_tree(src)
      out = File.join(dir, "installer.pkg")

      with_env("OMNIZIP_NO_RUST" => nil, "OMNIZIP_FFI_DYLIB" => old_dylib) do
        expect(library.supports_xar_store?).to be(false)
        expect(Omnizip::Backends.archive_write_xar([])).to be_nil
        create_pkg(out, src)
      end

      toc = toc_xml(out)
      expect(toc).to include("application/octet-stream")
      expect(toc).not_to include("application/x-gzip")
      # The fallback Ruby writer produced it (not a compressed Rust
      # archive and not a silent default).
      expect(toc).to include("<ctime>")

      expect(handler.read_entry(out, "Distribution"))
        .to eq(File.binread(File.join(src, "Distribution")))
    end
  end

  it "keeps the default (gzip) creation path compressed" do
    Dir.mktmpdir("xar-handler") do |dir|
      src = File.join(dir, "src")
      FileUtils.mkdir_p(src)
      build_tree(src)
      out = File.join(dir, "installer.pkg")

      Omnizip::Archive.create(out) do |archive|
        archive.add_file(File.join(src, "Distribution"))
      end

      toc = toc_xml(out)
      expect(toc).to include("application/x-gzip")
      expect(toc).not_to include("application/octet-stream")
    end
  end
end
