# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd8 do
  let(:algorithm) { described_class.new }

  describe ".metadata" do
    it "returns correct algorithm metadata" do
      metadata = described_class.metadata

      expect(metadata.name).to eq("ppmd8")
      expect(metadata.description).to include("PPMd8")
      expect(metadata.supports_streaming).to be true
    end
  end

  describe "#compress and #decompress" do
    let(:input_data) { "Hello, PPMd8 compression test!" }

    # The tier implements PPMd8 (Rust, the authority); the pure-Ruby
    # core ships PPMd7 only and refuses with RustBackendRequiredError
    # (a NotImplementedError). Pin BOTH behaviors.
    around do |example|
      prev = ENV.fetch("OMNIZIP_BACKEND", nil)
      ENV["OMNIZIP_BACKEND"] = "ruby"
      example.run
    ensure
      ENV["OMNIZIP_BACKEND"] = prev
    end

    it "raises RustBackendRequiredError when compressing" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.compress(StringIO.new(input_data), compressed)
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 compression needs the omnizip Rust engine/)
    end

    it "raises RustBackendRequiredError when decompressing" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))
      decompressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.decompress(compressed, decompressed)
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 decompression needs the omnizip Rust engine/)
    end

    it "raises RustBackendRequiredError with custom model order" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.compress(
          StringIO.new(input_data),
          compressed,
          model_order: 8,
        )
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 compression needs the omnizip Rust engine/)
    end

    it "raises RustBackendRequiredError with custom memory size" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.compress(
          StringIO.new(input_data),
          compressed,
          mem_size: 1 << 22,
        )
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 compression needs the omnizip Rust engine/)
    end

    it "raises RustBackendRequiredError with RESTART restoration method" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.compress(
          StringIO.new(input_data),
          compressed,
          restore_method: 0,
        )
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 compression needs the omnizip Rust engine/)
    end

    it "raises RustBackendRequiredError with CUT_OFF restoration method" do
      compressed = StringIO.new(String.new(encoding: Encoding::BINARY))

      expect do
        algorithm.compress(
          StringIO.new(input_data),
          compressed,
          restore_method: 1,
        )
      end.to raise_error(Omnizip::RustBackendRequiredError,
                         /PPMd8 compression needs the omnizip Rust engine/)
    end
  end

  describe "restoration methods" do
    it "handles RESTART restoration" do
      model = Omnizip::Algorithms::PPMd8::Model.new(6, 1 << 20, 0)
      expect(model.restoration_method).to be_a(
        Omnizip::Algorithms::PPMd8::RestorationMethod,
      )
    end

    it "handles CUT_OFF restoration" do
      model = Omnizip::Algorithms::PPMd8::Model.new(6, 1 << 20, 1)
      expect(model.restoration_method).to be_a(
        Omnizip::Algorithms::PPMd8::RestorationMethod,
      )
    end
  end

  describe "through the tier" do
    it "round-trips (Rust implements what the Ruby core never did)" do
      skip "omnizip-ffi cdylib not built" if Omnizip::Implementations::Rust::Library.instance.nil?

      prev = ENV.fetch("OMNIZIP_BACKEND", nil)
      ENV["OMNIZIP_BACKEND"] = "auto"
      begin
        data = "Hello, PPMd8 compression test!"
        compressed = Omnizip::Algorithms::PPMd8.compress(data, model_order: 6,
                                                               mem_size: 1 << 24)
        decompressed = Omnizip::Algorithms::PPMd8.decompress(
          compressed, model_order: 6, mem_size: 1 << 24
        )
        expect(decompressed).to eq(data)
      ensure
        ENV["OMNIZIP_BACKEND"] = prev
      end
    end
  end
end
