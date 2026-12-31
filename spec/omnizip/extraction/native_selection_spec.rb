# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "Omnizip::Extraction native selection" do
  let(:archives) { File.expand_path("../../examples/archives", __dir__) }

  before do
    skip "the native extension is not built" unless Omnizip::Extraction::Native.available?
  end

  # The pure-Ruby path, bypassing the tier switch, for comparison.
  def ruby_extract(archive, target, **options)
    ENV["OMNIZIP_EXTRACTION_PURE_RUBY"] = "1"
    Omnizip::Extraction::Archive.new(archive).extract(
      target, recursive_packages: true, **options
    )
  ensure
    ENV.delete("OMNIZIP_EXTRACTION_PURE_RUBY")
  end

  def routed_extract(archive, target, **options)
    Omnizip::Extraction::Archive.new(archive).extract(
      target, recursive_packages: true, **options
    )
  end

  def tree(dir)
    Dir.glob(File.join(dir, "**", "*"))
      .select { |path| File.file?(path) }
      .map { |path| [path.delete_prefix(dir).delete_prefix("/"), File.binread(path)] }
      .sort
  end

  it "selects explicit files through the native tier like the Ruby flow" do
    archive = File.join(archives, "several_files.zip")
    Dir.mktmpdir do |routed_dir|
      Dir.mktmpdir do |ruby_dir|
        routed_extract(archive, routed_dir, files: ["file2"])
        ruby_extract(archive, ruby_dir, files: ["file2"])
        expect(tree(routed_dir)).to eq(tree(ruby_dir))
        expect(tree(routed_dir).map(&:first)).to eq(["file2"])
      end
    end
  end

  it "selects by glob filter through the native tier like the Ruby flow" do
    archive = File.join(archives, "multi_nested.zip")
    Dir.mktmpdir do |routed_dir|
      Dir.mktmpdir do |ruby_dir|
        routed_extract(archive, routed_dir, filter: "*.txt")
        ruby_extract(archive, ruby_dir, filter: "*.txt")
        expect(tree(routed_dir)).to eq(tree(ruby_dir))
        expect(tree(routed_dir)).not_to be_empty
      end
    end
  end
end
