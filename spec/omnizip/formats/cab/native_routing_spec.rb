# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Omnizip::Formats::Native do
  # Fixtures shared with the microsoft-testsuite corpus. Full listing
  # + extraction parity runs on the fixtures the corpus covers with
  # extract cases; the encoding/dirwalk fixtures are list-only there
  # (non-UTF-8 names are lossy through the engine's String API, and
  # the dirwalk fixture's traversal names must not be written), so
  # they are compared on the Ruby side only.
  let(:fixtures) { File.expand_path("../fixtures/cabextract", __dir__) }
  let(:full_parity) do
    %w[case-ascii.cab case-utf8.cab dir.cab large-files-cab.cab mixed.cab simple.cab]
      .map { |name| File.join(fixtures, name) }
  end

  # The pure-Ruby path, bypassing the routing, for comparison.
  def ruby_cabinet(path)
    ENV["OMNIZIP_MICROSOFT_PURE_RUBY"] = "1"
    parser = Omnizip::Formats::CAB::Parser.new(Omnizip::Formats::System::IOSystem.new)
    parser.parse(path)
  ensure
    ENV.delete("OMNIZIP_MICROSOFT_PURE_RUBY")
  end

  def native_available?
    Omnizip::Formats::Native.available?
  end

  it "probes availability without raising" do
    expect { native_available? }.not_to raise_error
  end

  it "matches the pure-Ruby listing and extraction byte for byte" do
    skip "the native extension is not built" unless native_available?

    full_parity.each do |path|
      ruby = ruby_cabinet(path)
      routed = Omnizip::Formats::CAB::Decompressor.new.open(path)

      expect(routed.files.map { |f| f.filename.b }).to eq(ruby.files.map { |f| f.filename.b })
      expect(routed.files.map(&:length)).to eq(ruby.files.map(&:length))
      expect(routed.folders.map(&:comp_type)).to eq(ruby.folders.map(&:comp_type))
      expect(routed.set_id).to eq(ruby.set_id)
      expect(routed.length).to eq(ruby.length)

      Dir.mktmpdir do |ruby_dir|
        Dir.mktmpdir do |native_dir|
          ruby_decompressor = Omnizip::Formats::CAB::Decompressor.new
          ruby_extractor = Omnizip::Formats::CAB::Extractor.new(
            Omnizip::Formats::System::IOSystem.new, ruby_decompressor
          )
          ruby.files.each do |file|
            ruby_extractor.extract_file(file, File.join(ruby_dir, file.filename))
          end
          Omnizip::Formats::CAB::Decompressor.new.extract_all(routed, native_dir)

          ruby.files.each do |file|
            ruby_content = File.binread(File.join(ruby_dir, file.filename))
            native_content = File.binread(File.join(native_dir, file.filename))
            expect(native_content).to eq(ruby_content)
          end
        end
      end
    end
  end
end
