# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "omnizip/implementations/rust"

# Acceptance for omnizip-rs#763: OMNIZIP_BACKEND=rust lists zip/7z
# byte-identically to the Ruby readers on the spec corpus, and the
# Ruby readers stay the automatic fallback when the cdylib is absent,
# older than the metadata accessors, disabled by env, or errors.
RSpec.describe "archive entry listing through the Rust tier" do
  let(:library) { Omnizip::Implementations::Rust::Library }
  let(:zip_fixtures) do
    Dir.glob(File.expand_path("../../fixtures/zip/*.zip", __dir__)).sort
  end
  let(:seven_zip_fixtures) do
    Dir.glob(File.expand_path("../../fixtures/seven_zip/**/*.7z", __dir__)).sort
  end

  def tier_available?
    return false if library.resolve_path.nil?

    lib = library.instance
    !lib.nil? && lib.supports_arch_entry_metadata?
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

  def zip_listing(path)
    reader = Omnizip::Formats::Zip::Reader.new(path)
    [
      reader.list_entries(show_links: true),
      reader.list_entry_details,
      Omnizip.list_archive(path, format: :zip, details: true),
    ]
  end

  def seven_zip_listing(path)
    reader = Omnizip::Formats::SevenZip::Reader.new(path)
    entries = reader.list_files.map do |entry|
      [entry.name, entry.size, entry.compressed_size, entry.crc,
       entry.is_dir, entry.is_empty, entry.is_anti, entry.has_stream,
       entry.has_stream?, entry.mtime, entry.attributes]
    end
    [entries, Omnizip.list_archive(path, format: :seven_zip, details: true)]
  end

  def listing_for(path)
    path.end_with?(".zip") ? zip_listing(path) : seven_zip_listing(path)
  end

  def ruby_listing(path)
    with_env("OMNIZIP_NO_RUST" => "1", "OMNIZIP_BACKEND" => nil) do
      listing_for(path)
    end
  end

  # Returns [infos, listing]; infos is nil when the Rust reader rejects
  # the archive (the reader then falls back to the Ruby parse).
  def tier_listing(path)
    with_env("OMNIZIP_NO_RUST" => nil, "OMNIZIP_BACKEND" => "rust") do
      [Omnizip::Backends.archive_entry_infos(path), listing_for(path)]
    end
  end

  it "exposes the entry metadata accessors on the cdylib" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    with_env("OMNIZIP_NO_RUST" => nil, "OMNIZIP_BACKEND" => "rust") do
      path = File.expand_path("../../fixtures/zip/multi_file.zip", __dir__)
      infos = Omnizip::Backends.archive_entry_infos(path)
      expect(infos.map { |info| info[:name] }).to eq(["hello.txt", "data.txt"])
      expect(infos.first).to include(
        compressed_size: kind_of(Integer),
        crc32: kind_of(Integer),
        dos_time: kind_of(Integer),
        dos_date: kind_of(Integer),
        attributes: kind_of(Integer),
        kind: :regular,
      )
      expect(infos.first[:dos_time]).not_to be_nil
    end
  end

  it "lists every zip fixture identically through the Rust tier and the Ruby reader" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    zip_fixtures.each do |path|
      infos, tier = tier_listing(path)
      expect(infos).not_to be_nil, path
      expect(tier).to eq(ruby_listing(path)), path
    end
  end

  it "lists every 7z fixture identically through the Rust tier and the Ruby reader" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    tiered = []
    fallback = []
    seven_zip_fixtures.each do |path|
      ruby = ruby_listing(path)
      infos, tier = tier_listing(path)
      expect(tier).to eq(ruby), path
      (infos ? tiered : fallback) << path
    end

    # Three legacy fixtures carry invalid start-header CRCs (7zz sees
    # zero files); the Rust reader rejects them and the Ruby reader
    # stays the fallback. Everything else lists through Rust.
    expect(fallback.map { |path| File.basename(path) }.sort).to eq(
      ["simple_lzma.7z", "simple_lzma2.7z", "with_directory.7z"],
    )
    expect(tiered.size).to eq(seven_zip_fixtures.size - 3)
  end

  it "lists a symlinked zip archive identically" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    Dir.mktmpdir("omnizip_zip_listing") do |dir|
      path = File.join(dir, "links.zip")
      writer = Omnizip::Formats::Zip::Writer.new(path)
      writer.add_data("target.txt", "payload " * 100)
      writer.add_symlink("link.txt", "target.txt")
      writer.add_directory("sub/")
      writer.write

      infos, tier = tier_listing(path)
      expect(infos).not_to be_nil
      expect(tier).to eq(ruby_listing(path))
    end
  end

  it "lists a directory/empty-file/solid 7z archive identically" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    Dir.mktmpdir("omnizip_7z_listing") do |dir|
      path = File.join(dir, "mixed.7z")
      writer = Omnizip::Formats::SevenZip::Writer.new(path, solid: true)
      writer.add_directory_entry("dir/")
      writer.add_data("empty.txt", "")
      writer.add_data("data.txt", "hello solid " * 200)
      writer.write

      infos, tier = tier_listing(path)
      expect(infos).not_to be_nil
      expect(tier).to eq(ruby_listing(path))
    end
  end

  it "keeps OMNIZIP_BACKEND=ruby and OMNIZIP_NO_RUST=1 pure Ruby" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    zip_path = zip_fixtures.first
    seven_path = File.expand_path("../../fixtures/seven_zip/multi_file.7z", __dir__)

    [
      { "OMNIZIP_BACKEND" => "ruby", "OMNIZIP_NO_RUST" => nil },
      { "OMNIZIP_BACKEND" => nil, "OMNIZIP_NO_RUST" => "1" },
    ].each do |env|
      with_env(env) do
        expect(Omnizip::Backends.archive_entry_infos(zip_path)).to be_nil
        expect(Omnizip::Backends.archive_entry_infos(seven_path)).to be_nil
        expect(Omnizip::Backends.archive_entry_names(zip_path)).to be_nil
        expect(Omnizip::Formats::Zip::Reader.new(zip_path).list_entries)
          .not_to be_empty
        expect(Omnizip::Formats::SevenZip::Reader.new(seven_path).list_files)
          .not_to be_empty
      end
    end
  end

  it "falls back to the Ruby reader when the Rust archive open fails" do
    skip "omnizip-ffi cdylib lacks archive entry metadata accessors" unless tier_available?

    Dir.mktmpdir("omnizip_not_archive") do |dir|
      path = File.join(dir, "plain.bin")
      File.binwrite(path, "definitely not an archive")

      with_env("OMNIZIP_NO_RUST" => nil, "OMNIZIP_BACKEND" => "rust") do
        expect(Omnizip::Backends.archive_entry_infos(path)).to be_nil
        expect do
          Omnizip::Formats::Zip::Reader.new(path).list_entries
        end.to raise_error(Omnizip::FormatError)
      end
    end
  end
end
