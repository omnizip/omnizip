# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "digest"

# Interop with the official 7-Zip CLI: an archive whose LZMA2 coder declares
# a dictionary above 64 MiB and whose data forces a match more than 64 MiB
# back must extract byte-for-byte. This is the Sarasa Mono TC failure from
# #144, reproduced without committing a large fixture.
RSpec.describe "LZMA2 dictionary size interop with 7-Zip" do
  before do
    skip "7zz not available" unless SpecHelpers.command_available?("7zz")
  end

  it "extracts an archive whose declared dictionary exceeds 64 MiB" do
    Dir.mktmpdir("omnizip_7z_dict") do |tmpdir|
      anchor = Random.new(144).bytes(2 * 1024 * 1024)
      # The 64 MiB of filler pushes the repeated anchor past the window the
      # Ruby decoders used to clamp every declaration to.
      payload = anchor + ("\0" * (64 * 1024 * 1024)) + anchor
      input = File.join(tmpdir, "payload.bin")
      archive = File.join(tmpdir, "payload.7z")
      File.binwrite(input, payload)

      created = Dir.chdir(tmpdir) do
        system(
          "7zz", "a", "-t7z", "-m0=LZMA2:d=256m", "-mx=5",
          "payload.7z", "payload.bin",
          out: File::NULL, err: File::NULL
        )
      end
      expect(created).to be(true), "7zz failed to create the archive"

      reader = Omnizip::Formats::SevenZip::Reader.new(archive)
      reader.open
      coder = reader.stream_info.folders.first.coders.first
      dict_size = Omnizip::Algorithms::LZMA2::Properties.decode_dict_size(
        coder.properties.getbyte(0),
      )
      expect(dict_size).to be > (64 * 1024 * 1024)

      # A 2 MiB incompressible anchor stored twice is ~4 MiB unless the
      # decoder can reference the first copy from the second one. Seeing
      # roughly one copy proves 7-Zip emitted the long-distance matches the
      # extraction test depends on.
      expect(File.size(archive)).to be < (3 * 1024 * 1024)

      extract_dir = File.join(tmpdir, "extracted")
      Omnizip::Formats::SevenZip.open(archive) do |seven_zip|
        seven_zip.extract_all(extract_dir)
      end

      extracted = File.join(extract_dir, "payload.bin")
      expect(File.size(extracted)).to eq(payload.bytesize)
      expect(Digest::SHA256.file(extracted).hexdigest)
        .to eq(Digest::SHA256.hexdigest(payload))
    end
  end
end
