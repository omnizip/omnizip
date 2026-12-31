# frozen_string_literal: true

require "spec_helper"
require "fractor"
require "omnizip/parallel"
require "stringio"
require "tmpdir"
require "zlib"

# Trivial shareable worker used to exercise the pools inside a Ractor.
class RactorSpecDoublingWorker < Fractor::Worker
  def process(work)
    Fractor::WorkResult.new(result: work.input[:value] * 2, work: work)
  end
end

RSpec.describe "Ractor compatibility" do
  before do
    unless defined?(Ractor) && Ractor.respond_to?(:new)
      skip "Ractor is not available on #{RUBY_ENGINE}"
    end

    # Ruby 3.4's Windows Ractor runtime deadlocks under the full suite
    # (the same examples pass standalone); re-enable when Ruby fixes it.
    if Gem.win_platform? && RUBY_VERSION.start_with?("3.4.")
      skip "Ruby 3.4 Windows Ractor runtime is unstable under the full suite"
    end
  end

  before(:all) do
    # Ruby < 3.4 cannot autoload constants from a non-main Ractor; resolve
    # all autoloads once in the main Ractor on those versions.
    if defined?(Ractor) && Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4")
      Omnizip.preload_for_ractor!
    end
  end

  def ractor_value(ractor)
    ractor.respond_to?(:value) ? ractor.value : ractor.take
  end

  it "reads shareable constants and built-in registries from a Ractor" do
    result = ractor_value(Ractor.new do
      [
        Omnizip::VERSION,
        Omnizip::AlgorithmRegistry.available,
        Omnizip::AlgorithmRegistry.get(:deflate).name,
        Omnizip::ChecksumRegistry.get(:crc32).calculate("hello"),
        Omnizip::FilterRegistry.get(:delta).name,
        Omnizip::Metadata::MetadataRegistry.supports?(:zip, :filename),
        Omnizip::Converter::ConversionRegistry.strategies.length,
        Omnizip::Profile.list.length,
      ]
    end)

    expect(result[0]).to eq(Omnizip::VERSION)
    expect(result[1]).to include(:deflate, :lzma, :bzip2, :zstandard)
    expect(result[2]).to eq("Omnizip::Algorithms::Deflate")
    expect(result[3]).to eq(Omnizip::Checksums::Crc32.calculate("hello"))
    expect(result[4]).to eq("Omnizip::Filters::Delta")
    expect(result[5]).to be(true)
    expect(result[6]).to eq(3)
    expect(result[7]).to be >= 6
  end

  it "compresses and decompresses pure-Ruby codecs in a Ractor" do
    results = ractor_value(Ractor.new do
      data = "the quick brown fox jumps over the lazy dog. " * 10
      [
        Omnizip::Algorithms::Deflate,
        Omnizip::Algorithms::LZMA,
        Omnizip::Algorithms::LZMA2,
        Omnizip::Algorithms::BZip2,
        Omnizip::Algorithms::Zstandard,
        Omnizip::Algorithms::Deflate64,
      ].map do |klass|
        compressed = klass.compress(data)
        [klass.name, klass.decompress(compressed) == data]
      end
    end)

    results.each do |name, ok|
      expect(ok).to be(true), "#{name} failed round-trip inside a Ractor"
    end
  end

  it "keeps registry mutations local to the Ractor" do
    first = ractor_value(Ractor.new do
      Omnizip::AlgorithmRegistry.register(:ractor_only, Omnizip::Algorithms::Deflate)
      [
        Omnizip::AlgorithmRegistry.get(:ractor_only).name,
        Omnizip::AlgorithmRegistry.registered?(:ractor_only),
      ]
    end)

    expect(first).to eq(["Omnizip::Algorithms::Deflate", true])
    expect(Omnizip::AlgorithmRegistry.registered?(:ractor_only)).to be(false)
    expect(
      ractor_value(Ractor.new { Omnizip::AlgorithmRegistry.registered?(:ractor_only) }),
    ).to be(false)
  end

  it "isolates per-Ractor configuration" do
    result = ractor_value(Ractor.new do
      Omnizip::Formats.verbose = true
      Omnizip::Chunked.configuration.chunk_size = 4242
      Omnizip::Progress.configuration.default_reporter = :silent
      [
        Omnizip::Formats.verbose,
        Omnizip::Chunked.configuration.chunk_size,
        Omnizip::Progress.configuration.default_reporter,
      ]
    end)

    expect(result).to eq([true, 4242, :silent])
    expect(Omnizip::Formats.verbose).to be(false)
    expect(Omnizip::Chunked.configuration.chunk_size).not_to eq(4242)
    expect(Omnizip::Progress.configuration.default_reporter).to eq(:auto)
    expect(
      ractor_value(Ractor.new { Omnizip::Formats.verbose }),
    ).to be(false)
  end

  it "binds the Rust engine through the ffi gem in a Ractor when the cdylib is present" do
    Omnizip.preload_for_ractor!
    main_available = Omnizip::Implementations::Rust::Library.available?
    data = "ractable payload " * 40

    result = ractor_value(Ractor.new(data) do |payload|
      lib = Omnizip::Implementations::Rust::Library.instance
      [
        lib&.class&.name,
        Omnizip::Backends.for("deflate", :encode).to_s,
        Omnizip::Algorithms::Deflate.decompress(
          Omnizip::Algorithms::Deflate.compress(payload),
        ) == payload,
        lib&.compress("deflate", payload, 6),
      ]
    end)

    expect(result[2]).to be(true)
    if main_available
      expect(result[0]).to eq("Omnizip::Implementations::Rust::FfiLibrary")
      expect(result[1]).to eq("Omnizip::Backends::RustBackend")
      # Same engine, same input: the Ractor's bytes match the main Ractor's.
      expect(result[3]).to eq(
        Omnizip::Implementations::Rust::Library.instance.compress("deflate", data, 6),
      )
    else
      expect(result[0]).to be_nil
      expect(result[1]).to eq("Omnizip::Backends::RubyBackend")
    end
  end

  it "uses the Ractor-safe native extensions in a Ractor when they are present" do
    Omnizip.preload_for_ractor!
    nested = Omnizip::Extraction::Native.available?
    formats_available = Omnizip::Formats::Native.available?

    result = ractor_value(Ractor.new(nested) do |native|
      [
        Omnizip::Extraction::Native.available?,
        Omnizip::Formats::Native.available?,
        native ? Omnizip::Extraction::Native.detect("PK\x03\x04".b) : nil,
      ]
    end)

    expect(result[0]).to eq(nested)
    expect(result[1]).to eq(formats_available)

    next unless nested

    expect(result[2]).to eq("zip")

    Dir.mktmpdir("omnizip-ractor-native") do |dir|
      src = File.join(dir, "a.txt")
      zip = File.join(dir, "a.zip")
      File.binwrite(src, "native payload " * 10)
      Omnizip.compress_file(src, zip, format: :zip)
      claims = File.binread(zip)

      extracted = ractor_value(Ractor.new(claims) do |bytes|
        Omnizip::Extraction::Native.extract(bytes, "a.zip").map { |path, _| path }
      end)

      expect(extracted).to eq(["a.txt"])
    end
  end

  it "runs archive convenience operations in a Ractor" do
    Dir.mktmpdir("omnizip-ractor") do |dir|
      src = File.join(dir, "a.txt")
      out = File.join(dir, "a.zip")
      dst = File.join(dir, "out")
      File.binwrite(src, "archive payload " * 50)

      ok = ractor_value(Ractor.new(src, out, dst) do |source, archive, target|
        Omnizip.compress_file(source, archive, format: :zip)
        Omnizip.extract_archive(archive, target, format: :zip)
        File.binread(File.join(target, "a.txt")) == File.binread(source)
      end)

      expect(ok).to be(true)
    end
  end

  it "detects formats and resolves extraction/parity helpers in a Ractor" do
    result = ractor_value(Ractor.new do
      header = "MSCF\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
      [
        Omnizip::Formats::FormatDetector.detect_from_io(StringIO.new(header)),
        Omnizip::Extraction::FileMagic.detect_bytes(header),
        Omnizip::Extraction::Extractors::Extractor.for_magic_type(:gzip).name,
        Omnizip::Formats::Huffman::Encoder.build_fixed_codes[:literal][65][:bits],
        Omnizip::Parity::Galois16.multiply(3, 5),
      ]
    end)

    expected = [
      :cab,
      :cab,
      "Omnizip::Extraction::Extractors::GzipExtractor",
      8,
      15,
    ]
    expect(result).to eq(expected)
  end

  it "extracts a gzip stream through the nested extractor in a Ractor" do
    Dir.mktmpdir("omnizip-ractor-gz") do |dir|
      gz_path = File.join(dir, "a.gz")
      Zlib::GzipWriter.open(gz_path) { |gz| gz.write("nested payload " * 50) }

      contents = ractor_value(Ractor.new(gz_path) do |path|
        Dir.mktmpdir("omnizip-ractor-out") do |out|
          extractor = Omnizip::Extraction::Extractors::Extractor
            .for_magic_type(:gzip).new(path)
          extractor.extract(out)
          Dir.children(out).map { |name| File.binread(File.join(out, name)) }
        end
      end)

      expect(contents).to include("nested payload " * 50)
    end
  end

  it "loads format specifications (lutaml-model) in a Ractor" do
    lutaml = Gem::Specification.find_by_name("lutaml").version
    if lutaml < Gem::Version.new("0.12.29")
      skip "lutaml-model #{lutaml} predates Ractor support"
    end

    config_dir = File.expand_path("../../config/formats", __dir__)
    result = ractor_value(Ractor.new(config_dir) do |dir|
      spec = Omnizip::Formats::FormatSpecLoader.load("rar5", config_dir: dir)
      [spec.class.name, spec.format.name]
    end)

    expect(result).to eq(["Omnizip::Formats::FormatSpecification", "RAR5"])
  end

  it "instantiates the plugin manager per Ractor" do
    result = ractor_value(Ractor.new do
      Omnizip::Formats::PluginManager.instance.class.name
    end)

    expect(result).to eq("Omnizip::Formats::PluginManager")
  end

  it "discovers plugins in a Ractor from the main-Ractor snapshot" do
    Omnizip.preload_for_ractor!
    files = Omnizip::Context.shared(:plugin_files)

    result = ractor_value(Ractor.new do
      [
        Omnizip::Context.shared(:plugin_files),
        Omnizip::Formats::PluginManager.instance.discover_plugins,
      ]
    end)

    expect(files).to be_an(Array)
    expect(result[0]).to eq(files)
    expect(result[1]).to be_an(Array)
  end

  it "lists the built-in archive handlers in a fresh Ractor" do
    result = ractor_value(Ractor.new do
      [Omnizip::ArchiveHandler.available, Omnizip::ArchiveHandler.for(:zip).class.name]
    end)

    expect(result[0]).to include(:zip, :tar, :seven_zip, :rar)
    expect(result[0]).to eq(Omnizip::ArchiveHandler.available)
    expect(result[1]).to eq("Omnizip::ArchiveHandlers::ZipHandler")
  end

  it "reaches Parallel through the top-level autoload in a Ractor" do
    expect(ractor_value(Ractor.new { Omnizip::Parallel.name })).to eq("Omnizip::Parallel")
  end

  it "compresses PPMd7 in a Ractor on the pure-Ruby port or the engine" do
    payload = "payload " * 20
    Omnizip.preload_for_ractor!

    result = ractor_value(Ractor.new(payload) do |data|
      compressed = Omnizip::Algorithms::PPMd7.compress(data)
      [compressed.byteslice(0, 5), Omnizip::Algorithms::PPMd7.decompress(compressed) == data]
    end)

    expect(result).to eq(["PPMD\0".b, true])
  end

  it "publishes runtime read-only content from the main Ractor to every Ractor" do
    Omnizip::Context.share!(:ractor_spec_probe, [+"shared"])

    result = ractor_value(Ractor.new do
      value = Omnizip::Context.shared(:ractor_spec_probe)
      share_from_ractor = begin
        Omnizip::Context.share!(:ractor_spec_probe, ["nope"])
        :shared
      rescue Ractor::IsolationError
        :refused
      end
      [value, value.frozen?, Ractor.shareable?(value), share_from_ractor]
    end)

    expect(result).to eq([["shared"], true, true, :refused])
  end

  it "instantiates models (lutaml-model) in a Ractor" do
    lutaml = Gem::Specification.find_by_name("lutaml").version
    if lutaml < Gem::Version.new("0.12.29")
      skip "lutaml-model #{lutaml} keeps schema metadata in unshareable class ivars"
    end

    expect(
      ractor_value(Ractor.new { Omnizip::Models::CompressionOptions.new(level: 6).level }),
    ).to eq(6)
  end

  it "gives each Ractor an isolated Context while sharing global read-only data" do
    result = ractor_value(Ractor.new(Omnizip.context.object_id) do |main_id|
      context = Omnizip.context
      context.write(Omnizip::Context, :isolation_probe, :ractor)
      [
        context.class.name,
        context.object_id == main_id,
        Ractor.shareable?(context),
        Omnizip::Context.main?,
        context.read(Omnizip::Context, :isolation_probe),
        Omnizip::Context.current.equal?(context),
        Ractor.shareable?(Omnizip::Checksums::Crc32::TABLE),
        Omnizip::Parity::Galois16.log(1),
      ]
    end)

    expect(result).to eq(
      ["Omnizip::Context", false, false, false, :ractor, true, true, 0],
    )
    expect(Omnizip.context.read(Omnizip::Context, :isolation_probe)).to be_nil
  end

  it "runs the worker and thread pools inline in a Ractor" do
    result = ractor_value(Ractor.new do
      pool = Omnizip::Parallel::WorkerPool.new(
        worker_class: RactorSpecDoublingWorker,
        num_workers: 2,
      )
      pool.start
      pool.submit_batch([1, 2, 3].map { |n| Fractor::Work.new({ value: n }) })
      pool.run
      worker_values = pool.successful_results.map(&:result).sort
      pool.shutdown

      thread_results, thread_errors = Omnizip::Parallel::ThreadPool.new(size: 2)
        .map([1, 2, 3]) { |n| n * 3 }

      [worker_values, thread_results, thread_errors]
    end)

    expect(result).to eq([[2, 4, 6], [3, 6, 9], [nil, nil, nil]])
  end

  it "reads pure lookup tables and OLE dirents in a Ractor" do
    result = ractor_value(Ractor.new do
      dirent = Omnizip::Formats::Ole::Dirent.create(nil, type: :file, name: "a.txt")
      [
        Ractor.shareable?(Omnizip::Checksums::Crc32::TABLE),
        Ractor.shareable?(Omnizip::Checksums::Crc64::TABLE),
        Omnizip::Checksums::Crc32.calculate("abc"),
        dirent.name,
        dirent.children,
      ]
    end)

    expect(result).to eq(
      [true, true, Omnizip::Checksums::Crc32.calculate("abc"), "a.txt", []],
    )
  end

  it "preloads constants without loading the rubyzip gem over the compat namespace" do
    require "omnizip/rubyzip_compat"

    Omnizip.preload_for_ractor!

    expect(Zip::File).to equal(Omnizip::Zip::File)
    expect(Zip::Entry).to equal(Omnizip::Zip::Entry)
    expect(Omnizip::Zip::File.instance_method(:add).arity).to eq(-2)
  end
end
