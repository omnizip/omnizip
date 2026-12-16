# frozen_string_literal: true

require "stringio"
require "spec_helper"
require "omnizip/backends"
require "omnizip/implementations/rust"
require "omnizip/filters/xz_delta"

# Coverage gate for the LZMA/LZMA2 formats, filters, and checksums
# routed through the Rust tier: encode/decode must agree across the
# pure-Ruby reference and the cdylib paths, and the cdylib path must
# actually be exercised when OMNIZIP_BACKEND=rust.
RSpec.describe "Rust tier full algorithm coverage" do
  let(:library) { Omnizip::Implementations::Rust::Library }
  let(:unknown_size) { [0xFFFFFFFFFFFFFFFF].pack("Q<") }
  let(:filter_positions) { [0, 100, 4096] }

  def new_surfaces?
    lib = library.instance
    !lib.nil? && lib.supports_filters? && lib.supports_checksums? &&
      lib.supports_lzma2_decode?
  end

  def with_backend(mode)
    prev = ENV.fetch("OMNIZIP_BACKEND", nil)
    ENV["OMNIZIP_BACKEND"] = mode
    library.forget!
    yield
  ensure
    ENV["OMNIZIP_BACKEND"] = prev
    library.forget!
  end

  def sample_data
    rng = Random.new(12)
    {
      text: "the quick brown fox jumps over the lazy dog. " * 120,
      binary: rng.bytes(4096),
      empty: "".b,
    }
  end

  it "loads the new codec, filter, and checksum surfaces" do
    skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

    expect(library::CODECS).to include("lzma1", "lzma2")
    expect(library.instance.supports_filters?).to be true
    expect(library.instance.supports_checksums?).to be true
  end

  describe "LZMA algorithm" do
    it "round-trips in both directions across tiers" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      sample_data.each do |label, data|
        ruby_stream = with_backend("ruby") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA.new.compress(StringIO.new(data), out)
          out.string
        end
        expect(ruby_stream.byteslice(5, 8)).to eq(unknown_size)
        rust_decoded = with_backend("rust") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA.new.decompress(StringIO.new(ruby_stream), out)
          out.string
        end
        expect(rust_decoded).to eq(data), "ruby encode -> rust decode (#{label})"

        rust_stream = with_backend("rust") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA.new.compress(StringIO.new(data), out)
          out.string
        end
        expect(rust_stream.byteslice(5, 8)).to eq(unknown_size)
        ruby_decoded = with_backend("ruby") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA.new.decompress(StringIO.new(rust_stream), out)
          out.string
        end
        expect(ruby_decoded).to eq(data), "rust encode -> ruby decode (#{label})"
      end
    end

    it "round-trips raw (7z-style) LZMA streams" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = sample_data[:text]
      packed = with_backend("rust") do
        out = StringIO.new(+"".b)
        Omnizip::Algorithms::LZMA.new.compress(
          StringIO.new(data), out, raw_mode: true
        )
        out.string
      end
      expect(packed.bytesize).to be < data.bytesize
      restored = with_backend("rust") do
        out = StringIO.new(+"".b)
        Omnizip::Algorithms::LZMA.new(
          lzma2_mode: true, uncompressed_size: data.bytesize,
        ).decompress(StringIO.new(packed), out, size: data.bytesize)
        out.string
      end
      expect(restored).to eq(data)
    end
  end

  describe "LZMA2 algorithm" do
    it "round-trips standalone streams across tiers" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      sample_data.each do |label, data|
        stream = with_backend("ruby") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA2.new(dict_size: 1 << 16)
            .compress(StringIO.new(data), out)
          out.string
        end
        expect(stream.getbyte(0)).to eq(8)
        expect(stream.getbyte(-1)).to eq(0)
        decoded = with_backend("rust") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA2.new(dict_size: 1 << 16)
            .decompress(StringIO.new(stream), out)
          out.string
        end
        expect(decoded).to eq(data), "ruby encode -> rust decode (#{label})"

        rust_stream = with_backend("rust") do
          out = StringIO.new(+"".b)
          Omnizip::Algorithms::LZMA2.new(dict_size: 1 << 16)
            .compress(StringIO.new(data), out)
          out.string
        end
        expect(rust_stream.getbyte(0)).to eq(8)
        expect(rust_stream.getbyte(-1)).to eq(0)
      end
    end

    it "round-trips raw 7z-style LZMA2 chunk streams" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = sample_data[:text]
      packed = with_backend("rust") do
        out = StringIO.new(+"".b)
        Omnizip::Algorithms::LZMA2.new(dict_size: 1 << 16)
          .compress(
            StringIO.new(data), out,
            standalone: false, raw_mode: true
          )
        out.string
      end
      restored = with_backend("rust") do
        out = StringIO.new(+"".b)
        Omnizip::Algorithms::LZMA2.new(dict_size: 1 << 16, raw_mode: true)
          .decompress(StringIO.new(packed), out)
        out.string
      end
      expect(restored).to eq(data)
    end
  end

  describe "LZMA_Alone and Lzip formats" do
    it "round-trips through the Rust tier with metadata" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = sample_data[:text]

      alone = StringIO.new(+"".b)
      with_backend("rust") do
        Omnizip::Formats::LzmaAlone.compress_stream(StringIO.new(data), alone)
      end
      decoded = StringIO.new(+"".b)
      meta = with_backend("rust") do
        Omnizip::Formats::LzmaAlone.decompress_stream(
          StringIO.new(alone.string), decoded
        )
      end
      expect(decoded.string).to eq(data)
      expect(meta[:dict_size]).to eq(8 * 1024 * 1024)
      expect(meta[:lc]).to eq(3)
      expect(meta[:pb]).to eq(2)

      lz = StringIO.new(+"".b)
      with_backend("rust") do
        Omnizip::Formats::Lzip.compress_stream(StringIO.new(data), lz)
      end
      expect(lz.string.byteslice(0, 6)).to eq("LZIP".b + [1, 22].pack("CC"))
      decoded_lz = StringIO.new(+"".b)
      lz_meta = with_backend("rust") do
        Omnizip::Formats::Lzip.decompress_stream(
          StringIO.new(lz.string), decoded_lz
        )
      end
      expect(decoded_lz.string).to eq(data)
      expect(lz_meta[:version]).to eq(1)
      expect(lz_meta[:dict_size]).to eq(4 * 1024 * 1024)
    end
  end

  describe "filters" do
    def filter_factories
      [
        -> { Omnizip::Filters::BcjX86.new },
        -> { Omnizip::Filters::BcjArm.new },
        -> { Omnizip::Filters::BcjArm64.new },
        -> { Omnizip::Filters::BcjPpc.new },
        -> { Omnizip::Filters::BcjSparc.new },
        -> { Omnizip::Filters::BcjIa64.new },
        -> { Omnizip::Filters::BCJ.new(architecture: :x86) },
        -> { Omnizip::Filters::BCJ.new(architecture: :arm64) },
        -> { Omnizip::Filters::Delta.new(3) },
      ]
    end

    it "matches Ruby reference output byte-for-byte and round-trips" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      rng = Random.new(7)
      data = (0..1023).map { rng.rand(256) }.pack("C*")
      data += [0xE8, 0x01, 0x00, 0x00, 0x00, 0xE9, 0xFF, 0xFF, 0xFF, 0xFF].pack("C*")

      filter_factories.each_with_index do |factory, idx|
        filter_positions.each do |position|
          ruby_enc = with_backend("ruby") { factory.call.encode(data, position) }
          rust_enc = with_backend("rust") { factory.call.encode(data, position) }
          expect(rust_enc).to eq(ruby_enc), "filter #{idx} encode at #{position}"
          rust_dec = with_backend("rust") { factory.call.decode(rust_enc, position) }
          expect(rust_dec).to eq(data), "filter #{idx} decode at #{position}"
        end
      end
    end

    it "keeps stateful XZ delta history across chunks" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = (0..899).map { |i| (i * 13) % 256 }.pack("C*")
      ruby_chunks = with_backend("ruby") do
        filter = Omnizip::Filters::XzDeltaFilter.new(4)
        [filter.encode(data[0, 300]), filter.encode(data[300, 300]), filter.encode(data[600..])]
      end
      rust_chunks = with_backend("rust") do
        filter = Omnizip::Filters::XzDeltaFilter.new(4)
        [filter.encode(data[0, 300]), filter.encode(data[300, 300]), filter.encode(data[600..])]
      end
      expect(rust_chunks).to eq(ruby_chunks)
      restored = with_backend("rust") do
        filter = Omnizip::Filters::XzDeltaFilter.new(4)
        rust_chunks.map { |chunk| filter.decode(chunk) }.join
      end
      expect(restored).to eq(data)
    end
  end

  describe "checksums" do
    it "matches Ruby reference incremental CRC32 and CRC64 values" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = (0..499).map { |i| (i * 29) % 256 }.pack("C*")
      %i[Crc32 Crc64].each do |klass_name|
        klass = Omnizip::Checksums.const_get(klass_name)
        ruby = with_backend("ruby") do
          crc = klass.new
          crc.update(data[0, 123])
          crc.update(data[123, 200])
          crc.update(data[323..])
          crc.finalize
        end
        rust = with_backend("rust") do
          crc = klass.new
          crc.update(data[0, 123])
          crc.update(data[123, 200])
          crc.update(data[323..])
          crc.finalize
        end
        expect(rust).to eq(ruby), "#{klass_name} incremental value"
      end
    end
  end

  describe "Bzip2 file framing" do
    it "writes a single standard BZh header and round-trips" do
      skip "omnizip-ffi cdylib lacks new tier surfaces" unless new_surfaces?

      data = "bzip2 file wrapper payload " * 50
      out = StringIO.new(+"".b)
      Omnizip::Formats::Bzip2File.compress_stream(StringIO.new(data), out)
      bytes = out.string
      expect(bytes.byteslice(0, 4)).to eq("BZh9".b)
      expect(bytes.byteslice(4, 3)).not_to eq("BZh".b)
      decoded = StringIO.new(+"".b)
      Omnizip::Formats::Bzip2File.decompress_stream(StringIO.new(bytes), decoded)
      expect(decoded.string).to eq(data)
    end
  end
end
