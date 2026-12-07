# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "zlib"

# A stream's declared dictionary size is honored instead of being clamped,
# back-references are validated against the bytes the window still retains,
# and an explicit protective ceiling refuses oversized declarations before
# decoding starts. See issue #144.
RSpec.describe "declared dictionary size handling in the Ruby LZMA decoders" do
  # Above the 64 MiB the decoders used to clamp every declaration to.
  let(:declared) { 128 * 1024 * 1024 }

  def lzma2_encoder(dict_size: 1 << 20)
    Omnizip::Implementations::XZUtils::LZMA2::Encoder.new(
      standalone: false,
      dict_size: dict_size,
    )
  end

  describe "XzUtilsDecoder in LZMA2 chunk mode" do
    it "honors a declaration above 64 MiB" do
      decoder = Omnizip::Algorithms::XzUtilsDecoder.new(
        StringIO.new("".b),
        lzma2_mode: true,
        lc: 3,
        lp: 0,
        pb: 2,
        dict_size: declared,
        uncompressed_size: 0,
      )

      expect(decoder.dict_size).to eq(declared)
    end

    it "decodes short data under a 4 GiB declaration without allocating the window" do
      data = "short data under a huge declared dictionary"
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new(lzma2_encoder.encode(data)),
        raw_mode: true,
        dict_size: 0xFFFFFFFF,
      )

      expect(decoder.decode_stream).to eq(data)
    end
  end

  describe "XZUtils LZMA2 decoder" do
    it "keeps a declaration above 64 MiB in raw mode" do
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new(lzma2_encoder.encode("x")),
        raw_mode: true,
        dict_size: declared,
      )

      expect(decoder.dict_size).to eq(declared)
    end

    it "decodes a declaration above 64 MiB from the standalone property byte" do
      properties = Omnizip::Algorithms::LZMA2::Properties.new(declared)
      stream = properties.prop_byte.chr.b + "\x00".b
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new(stream),
      )

      expect(decoder.dict_size).to eq(
        Omnizip::Algorithms::LZMA2::Properties.decode_dict_size(properties.prop_byte),
      )
      expect(decoder.dict_size).to be > (64 * 1024 * 1024)
    end
  end

  # Rewrite the single-byte LZMA2 filter property inside an XZ block header
  # and refresh the header CRC, producing an otherwise identical stream that
  # declares `prop` as its dictionary size.
  def with_lzma2_property(xz, prop)
    header_size = (xz.getbyte(12) + 1) * 4
    header = xz.byteslice(12, header_size)
    filter_at = header.index("\x21\x01".b)
    raise "LZMA2 filter not found in block header" unless filter_at

    patched = xz.dup
    patched.setbyte(12 + filter_at + 2, prop)
    crc = Zlib.crc32(patched.byteslice(12, header_size - 4))
    patched[12 + header_size - 4, 4] = [crc].pack("V")
    patched
  end

  describe "XZ block decoder" do
    it "honors property 40 (UINT32_MAX) without allocating the declared window" do
      data = "xz block dictionary declaration " * 100
      xz = Omnizip::Formats::Xz.create(data, nil, dict_size: 4096).b
      patched = with_lzma2_property(xz, 40)

      expect(Omnizip::Formats::Xz::Reader.new(StringIO.new(patched)).read)
        .to eq(data)
    end
  end

  describe "distance validation against the retained window" do
    # A 16 KiB block repeats after 32 KiB of unrelated data, so the encoder
    # emits a match whose distance does not fit a 4 KiB window.
    let(:data) do
      first = Random.new(1).bytes(16 * 1024)
      middle = Random.new(2).bytes(16 * 1024)
      first + middle + first
    end

    it "rejects a reference the window no longer retains" do
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new(lzma2_encoder.encode(data)),
        raw_mode: true,
        dict_size: 4096,
      )

      expect { decoder.decode_stream }.to raise_error(
        Omnizip::DecompressionError,
        /Invalid distance: \d+ \(dictionary holds 4096 bytes\)/,
      )
    end

    it "decodes the same stream when the window retains the reference" do
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new(lzma2_encoder.encode(data)),
        raw_mode: true,
        dict_size: 1 << 20,
      )

      expect(decoder.decode_stream).to eq(data)
    end

    it "rejects an overwritten reference in the 7-Zip SDK decoder" do
      # Compressible data keeps the SDK encoder fast; the repeated anchor
      # still forces a match beyond the 4 KiB window declared below.
      anchor = (0...8192).map { |i| (i % 251).chr }.join
      sdk_data = anchor + ("\0" * 8192) + anchor
      sink = StringIO.new
      Omnizip::Implementations::SevenZip::LZMA::Encoder.new(
        sink, dict_size: 1 << 20
      ).encode_stream(sdk_data)

      # Patch the header so it declares a 4 KiB dictionary.
      patched = sink.string.dup
      patched[1, 4] = [4096].pack("V")

      expect do
        Omnizip::Implementations::SevenZip::LZMA::Decoder.new(
          StringIO.new(patched),
        ).decode_stream
      end.to raise_error(Omnizip::DecompressionError, /Invalid distance/)
    end
  end

  describe "protective ceiling (OMNIZIP_MAX_DICT_SIZE)" do
    around do |example|
      previous = ENV.fetch("OMNIZIP_MAX_DICT_SIZE", nil)
      ENV["OMNIZIP_MAX_DICT_SIZE"] = (8 * 1024).to_s
      example.run
    ensure
      if previous
        ENV["OMNIZIP_MAX_DICT_SIZE"] = previous
      else
        ENV.delete("OMNIZIP_MAX_DICT_SIZE")
      end
    end

    it "refuses an LZMA2 declaration above the ceiling before decoding" do
      expect do
        Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
          StringIO.new("".b),
          raw_mode: true,
          dict_size: 64 * 1024,
        )
      end.to raise_error(Omnizip::DecompressionError, /OMNIZIP_MAX_DICT_SIZE/)
    end

    it "names the declared size and the ceiling in the error" do
      expect do
        Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
          StringIO.new("".b),
          raw_mode: true,
          dict_size: 64 * 1024,
        )
      end.to raise_error(Omnizip::DecompressionError, /65536 bytes.*8192 bytes/m)
    end

    it "refuses a .lzma header declaration above the ceiling" do
      header = [0x5D].pack("C") + [64 * 1024].pack("V") + [0].pack("Q<")

      expect do
        Omnizip::Algorithms::LZMA::LzmaAloneDecoder.new(StringIO.new(header))
      end.to raise_error(Omnizip::DecompressionError, /OMNIZIP_MAX_DICT_SIZE/)
    end
  end

  describe "without a configured ceiling" do
    around do |example|
      previous = ENV.fetch("OMNIZIP_MAX_DICT_SIZE", nil)
      ENV.delete("OMNIZIP_MAX_DICT_SIZE")
      example.run
    ensure
      ENV["OMNIZIP_MAX_DICT_SIZE"] = previous if previous
    end

    it "accepts a declaration above 64 MiB" do
      decoder = Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
        StringIO.new("".b),
        raw_mode: true,
        dict_size: declared,
      )

      expect(decoder.dict_size).to eq(declared)
    end

    it "rejects a declaration above the format maximum" do
      expect do
        Omnizip::Implementations::XZUtils::LZMA2::Decoder.new(
          StringIO.new("".b),
          raw_mode: true,
          dict_size: 0x100000000,
        )
      end.to raise_error(Omnizip::DecompressionError, /above the format maximum/)
    end
  end
end
