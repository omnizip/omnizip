# frozen_string_literal: true

require "spec_helper"
require "etc"
require "fileutils"
require "tmpdir"

# Parallel Ractor stress smoke: several workers compress/decompress and
# extract archives at the same time. Complements ractor_spec.rb (single
# worker behaviour) and runs in the normal suite on Ruby 3.3-4.1 CRuby.
RSpec.describe "Ractor parallel execution" do
  before do
    unless defined?(Ractor) && Ractor.respond_to?(:new)
      skip "Ractor is not available on #{RUBY_ENGINE}"
    end

    # Ruby 3.4's Windows Ractor runtime deadlocks under the full suite;
    # the same platform gate as spec/omnizip/ractor_spec.rb applies.
    if Gem.win_platform? && RUBY_VERSION.start_with?("3.4.")
      skip "Ruby 3.4 Windows Ractor runtime is unstable under the full suite"
    end
  end

  before(:all) do
    if defined?(Ractor) && Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4")
      Omnizip.preload_for_ractor!
    end
  end

  def ractor_value(ractor)
    ractor.respond_to?(:value) ? ractor.value : ractor.take
  end

  def parallel_workers(tasks)
    [[Etc.nprocessors, 2].max, tasks, 4].min
  end

  def slices_for(items, workers)
    size = (items.size.to_f / workers).ceil
    items.each_slice(size).to_a
  end

  it "compresses and decompresses payloads in parallel Ractors deterministically" do
    payloads = (0...4).map { |i| "parallel ractor payload #{i} " * 100 }
    payloads = Ractor.make_shareable(payloads.map(&:b))
    workers = parallel_workers(payloads.length)

    expected = payloads.map { |p| Omnizip::Algorithms::Deflate.compress(p) }
    compressed = slices_for(payloads, workers).map do |slice|
      Ractor.new(slice) do |part|
        klass = Omnizip::Algorithms::Deflate
        part.map { |payload| klass.compress(payload) }
      end
    end.map { |ractor| ractor_value(ractor) }.flatten(1)

    expect(compressed).to eq(expected)

    pairs = Ractor.make_shareable(expected.zip(payloads))
    round_trips = slices_for(pairs, workers).map do |slice|
      Ractor.new(slice) do |part|
        klass = Omnizip::Algorithms::Deflate
        part.all? { |blob, plain| klass.decompress(blob) == plain }
      end
    end.map { |ractor| ractor_value(ractor) }

    expect(round_trips).to all(be(true))
  end

  it "round-trips mixed codecs across concurrent Ractors" do
    payloads = Ractor.make_shareable(
      (0...16).map { |i| "mixed codec stress #{i} " * 60 },
    )
    workers = parallel_workers(payloads.length)

    results = slices_for(payloads, workers).map do |slice|
      Ractor.new(slice) do |part|
        codecs = [Omnizip::Algorithms::Deflate, Omnizip::Algorithms::LZMA]
        part.map do |payload|
          codecs.all? do |klass|
            blob = klass.compress(payload)
            klass.decompress(blob) == payload
          end
        end
      end
    end.map { |ractor| ractor_value(ractor) }.flatten(1)

    expect(results.flatten).to all(be(true))
  end

  it "extracts several archives concurrently in Ractors" do
    Dir.mktmpdir("omnizip-ractor-parallel") do |dir|
      tasks = build_archive_tasks(dir)
      extracted = Ractor.make_shareable(tasks).map do |archive, dest, expected|
        Ractor.new(archive, dest, expected) do |a, d, e|
          Omnizip.extract_archive(a, d, format: :zip)
          File.binread(File.join(d, "payload.txt")) == e
        end
      end.map { |ractor| ractor_value(ractor) }

      expect(extracted).to all(be(true))
    end
  end

  def build_archive_tasks(dir)
    (0...3).map do |index|
      src_dir = File.join(dir, "src-#{index}")
      FileUtils.mkdir_p(src_dir)
      src = File.join(src_dir, "payload.txt")
      content = "archive payload #{index} " * 80
      File.binwrite(src, content)
      archive = File.join(dir, "archive-#{index}.zip")
      Omnizip.compress_file(src, archive, format: :zip)
      [archive, File.join(dir, "out-#{index}"), content]
    end
  end
end
