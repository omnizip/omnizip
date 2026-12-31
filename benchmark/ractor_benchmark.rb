#!/usr/bin/env ruby
# frozen_string_literal: true

# Repeatable serial-vs-Ractor benchmark for Omnizip codecs and archives.
#
# Measures wall-clock time for the same work on the main Ractor (serial)
# and spread across worker Ractors (parallel). Designed to be run on
# Ruby 4.0 and Ruby 4.1 to compare Ractor-local GC behaviour, but makes
# no claims of its own: every number printed is measured in this process.
#
#   bundle exec ruby benchmark/ractor_benchmark.rb
#   bundle exec ruby benchmark/ractor_benchmark.rb --quick
#   ~/.rubies/ruby-4.1.0/bin/ruby benchmark/ractor_benchmark.rb
#
# See benchmark/README.md for options and methodology.

begin
  require "omnizip"
rescue LoadError
  $LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
  require "omnizip"
end
require "etc"
require "fileutils"
require "json"
require "optparse"
require "stringio"
require "tmpdir"

# Namespace for the Ractor benchmark. Kept separate from Benchmark::* in
# run_benchmarks.rb so both scripts can be loaded in one process.
module RactorBench
  CODECS = {
    "zstd" => "Zstandard",
    "deflate" => "Deflate",
    "lzma" => "LZMA",
    "lzma2" => "LZMA2",
    "bzip2" => "BZip2",
    "ppmd7" => "PPMd7",
    "gzip" => "gzip",
  }.freeze
  ARCHIVE_FORMATS = %w[zip tar].freeze
  ENTRY_NAME = "payload.bin"
  TEXT_UNIT = "omnizip ractor-local gc benchmark payload; " \
              "the quick brown fox jumps over the lazy dog.\n"

  # Small timing, median and Ractor plumbing helpers.
  module Support
    module_function

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def median(samples)
      sorted = samples.sort
      mid = sorted.length / 2
      return sorted[mid] if sorted.length.odd?

      (sorted[mid - 1] + sorted[mid]) / 2.0
    end

    def ractor_value(ractor)
      ractor.respond_to?(:value) ? ractor.value : ractor.take
    end

    def shareable(value)
      Ractor.make_shareable(value)
    end

    def serial_call(method_name, args)
      Workers.public_send(method_name, args)
    end

    def parallel_call(method_name, args, workers)
      worker_arg_slices(args, workers).map do |slice_args|
        spawn_worker(method_name, slice_args)
      end.map { |ractor| ractor_value(ractor) }
    end

    def worker_arg_slices(args, workers)
      items = args.first
      count = [workers, items.size].min
      items.each_slice((items.size.to_f / count).ceil).map do |slice|
        shareable([slice, *args[1..]])
      end
    end

    def spawn_worker(method_name, slice_args)
      Ractor.new([method_name, slice_args]) do |name, args|
        RactorBench::Workers.public_send(name, args)
      end
    end
  end

  # Worker bodies run inside Ractors, so they must not capture outer locals.
  module Workers
    module_function

    def codec_compress(args)
      payloads, codec = args
      payloads.map { |payload| compress_payload(payload, codec) }
    end

    def codec_decompress(args)
      pairs, codec = args
      ok = pairs.all? do |blob, plain|
        decompress_payload(blob, codec) == plain
      end
      [ok, pairs.length]
    end

    def archive_create(args)
      tasks, format = args
      tasks.map do |source, archive|
        Omnizip.compress_file(source, archive, format: format.to_sym)
        archive
      end
    end

    def archive_extract(args)
      tasks, format = args
      ok = tasks.all? do |archive, dest, expected|
        Omnizip.extract_archive(archive, dest, format: format.to_sym)
        File.binread(File.join(dest, ENTRY_NAME)) == expected
      end
      [ok, tasks.length]
    end

    def compress_payload(payload, codec)
      return gzip_compress(payload) if codec == "gzip"

      codec_class(codec).compress(payload)
    end

    def decompress_payload(blob, codec)
      return gzip_decompress(blob) if codec == "gzip"

      codec_class(codec).decompress(blob)
    end

    def codec_class(codec)
      Omnizip::Algorithms.const_get(CODECS.fetch(codec))
    end

    # Deterministic gzip member (fixed mtime and entry name).
    def gzip_compress(payload)
      output = binary_string_io
      Omnizip::Formats::Gzip.compress_stream(
        StringIO.new(payload), output,
        level: 6, mtime: Time.at(0), original_name: "payload"
      )
      output.string
    end

    def gzip_decompress(blob)
      output = binary_string_io
      Omnizip::Formats::Gzip.decompress_stream(StringIO.new(blob), output)
      output.string
    end

    def binary_string_io
      io = StringIO.new
      io.set_encoding(Encoding::BINARY)
      io
    end
  end

  # Command-line options.
  class Options
    attr_reader :workers, :payloads, :size, :iterations, :codecs,
                :archives, :json_path

    def initialize(argv)
      set_defaults
      build_parser.parse!(argv)
      validate!
    end

    def set_defaults
      @workers = [Etc.nprocessors, 4].min
      @payloads = [@workers * 2, 4].max
      @size = 65_536
      @iterations = 2
      @codecs = %w[zstd deflate gzip]
      @archives = %w[zip tar]
      @json_path = nil
    end

    def build_parser
      OptionParser.new do |parser|
        parser.banner = "Usage: ruby benchmark/ractor_benchmark.rb [options]"
        add_workload_options(parser)
        add_selection_options(parser)
        add_output_options(parser)
      end
    end

    def add_workload_options(parser)
      parser.on("--workers N", Integer, "Worker Ractors") { |v| @workers = v }
      parser.on("--payloads N", Integer, "Payloads per run") { |v| @payloads = v }
      parser.on("--size BYTES", Integer, "Bytes per payload") { |v| @size = v }
      parser.on("--iterations N", Integer, "Timed repeats") { |v| @iterations = v }
      parser.on("-q", "--quick", "Small workload (fast smoke)") { apply_quick }
    end

    def add_selection_options(parser)
      parser.on("--codecs LIST", "Comma-separated codecs") do |list|
        @codecs = split_list(list)
      end
      parser.on("--archives LIST", "Comma-separated formats") do |list|
        @archives = split_list(list)
      end
    end

    def add_output_options(parser)
      parser.on("--json FILE", "Write results as JSON") do |file|
        @json_path = file
      end
      parser.on("-h", "--help", "Show this help") do
        puts parser
        exit
      end
    end

    def apply_quick
      @workers = [Etc.nprocessors, 2].min
      @payloads = 4
      @size = 32_768
      @iterations = 1
      @codecs = %w[zstd deflate]
      @archives = %w[zip]
    end

    def split_list(list)
      list.split(",").map(&:strip).reject(&:empty?)
    end

    def validate!
      validate_positive!
      validate_names!
    end

    def validate_positive!
      values = { workers: @workers, payloads: @payloads,
                 size: @size, iterations: @iterations }
      values.each do |name, value|
        next if value >= 1

        raise OptionParser::InvalidArgument, "--#{name} must be >= 1"
      end
    end

    def validate_names!
      unknown = @codecs - CODECS.keys
      unless unknown.empty?
        raise OptionParser::InvalidArgument,
              "unknown codecs: #{unknown.join(', ')}"
      end

      unknown = @archives - ARCHIVE_FORMATS
      return if unknown.empty?

      raise OptionParser::InvalidArgument,
            "unknown archives: #{unknown.join(', ')}"
    end
  end

  # Deterministic shareable payloads (frozen binary strings) for workers.
  class Payloads
    attr_reader :size

    def initialize(count, size)
      @size = size
      @strings = build(count, size)
    end

    def to_a
      @strings
    end

    private

    def build(count, size)
      Support.shareable(
        (0...count).map { |index| make_payload(index, size) },
      )
    end

    def make_payload(index, size)
      unit = "#{TEXT_UNIT}seed=#{index} row=#{index * 7919}\n"
      repeats = (size / unit.bytesize) + 1
      (unit * repeats).byteslice(0, size).b.freeze
    end
  end

  # Runs one operation over timed iterations, alternating serial and
  # parallel order so cache and thermal bias do not favour one mode.
  class OperationRunner
    def initialize(iterations)
      @iterations = iterations
    end

    def run(serial_work, parallel_work)
      samples = { serial: [], parallel: [] }
      results = {}
      @iterations.times do |index|
        modes_for(index).each do |mode|
          work = mode == :serial ? serial_work : parallel_work
          results[mode] = sample(mode, samples, work)
        end
      end
      [samples, results[:serial], results[:parallel]]
    end

    private

    def modes_for(index)
      index.even? ? %i[serial parallel] : %i[parallel serial]
    end

    def sample(mode, samples, work)
      GC.start
      started = Support.now
      result = work.call
      samples[mode] << (Support.now - started)
      result
    end
  end

  # Shared row builder for benchmark results.
  module Rows
    module_function

    def build(context, samples, consistent)
      serial = Support.median(samples[:serial])
      parallel = Support.median(samples[:parallel])
      context.merge(
        "iterations" => samples[:serial].length,
        "serial_seconds" => serial,
        "parallel_seconds" => parallel,
        "speedup" => serial.positive? ? serial / parallel : nil,
        "consistent" => consistent,
        "serial_samples" => samples[:serial],
        "parallel_samples" => samples[:parallel],
      )
    end
  end

  # Compress and decompress payloads serially and in Ractors.
  class CodecBenchmark
    COMPRESS_COMBINE = ->(parts) { parts.flatten(1) }
    DECOMPRESS_COMBINE = lambda do |parts|
      [parts.all?(&:first), parts.sum { |(_, count)| count }]
    end

    def initialize(payloads, options)
      @payloads = payloads.to_a
      @options = options
      @runner = OperationRunner.new(options.iterations)
      @workers = [options.workers, @payloads.length].min
    end

    def run
      @options.codecs.flat_map { |codec| benchmark_codec(codec) }
    end

    private

    def benchmark_codec(codec)
      compressed = Support.shareable(
        Workers.codec_compress([@payloads, codec]),
      )
      [compress_row(codec), decompress_row(codec, compressed)]
    end

    def compress_row(codec)
      args = [@payloads, codec]
      serial_work = -> { Support.serial_call(:codec_compress, args) }
      parallel_work = lambda do
        COMPRESS_COMBINE.call(
          Support.parallel_call(:codec_compress, args, @workers),
        )
      end
      samples, serial, parallel = @runner.run(serial_work, parallel_work)
      consistent = serial == parallel && serial.length == @payloads.length
      Rows.build(context(codec, "compress"), samples, consistent)
    end

    def decompress_row(codec, compressed)
      args = Support.shareable(
        [compressed.zip(@payloads), codec],
      )
      serial_work = -> { Support.serial_call(:codec_decompress, args) }
      parallel_work = lambda do
        DECOMPRESS_COMBINE.call(
          Support.parallel_call(:codec_decompress, args, @workers),
        )
      end
      samples, serial, parallel = @runner.run(serial_work, parallel_work)
      consistent = serial[0] && serial == parallel &&
        serial[1] == @payloads.length
      Rows.build(context(codec, "decompress"), samples, consistent)
    end

    def context(codec, operation)
      { "suite" => "codec", "target" => codec, "operation" => operation,
        "workers" => @workers, "tasks" => @payloads.length,
        "payload_bytes" => @options.size }
    end
  end

  # Temp workspace for archive creation/extraction tasks.
  class ArchiveWorkspace
    attr_reader :sources

    def initialize(format, root, payloads)
      @format = format
      @root = File.join(root, format)
      @sources = build_sources(payloads)
      @sequence = 0
    end

    def creation_tasks
      @sources.map do |source|
        [source, path("archive", ".#{@format}")]
      end
    end

    def extraction_tasks(archives, payloads)
      archives.zip(payloads).map do |archive, payload|
        [archive, path("extract", ""), payload]
      end
    end

    def archive_paths
      @sources.each_with_index.map do |source, index|
        archive = File.join(@root, "prebuilt", "archive-#{index}.#{@format}")
        FileUtils.mkdir_p(File.dirname(archive))
        Omnizip.compress_file(source, archive, format: @format.to_sym)
        archive
      end
    end

    private

    def build_sources(payloads)
      dir = File.join(@root, "src")
      FileUtils.mkdir_p(dir)
      payloads.each_with_index.map do |payload, index|
        path = File.join(dir, "src-#{index}", ENTRY_NAME)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, payload)
        path
      end
    end

    def path(prefix, suffix)
      @sequence += 1
      dir = File.join(@root, "tmp")
      FileUtils.mkdir_p(dir)
      File.join(dir, "#{prefix}-#{@sequence}#{suffix}")
    end
  end

  # Create and extract archives serially and in Ractors.
  class ArchiveBenchmark
    CREATE_COMBINE = ->(parts) { parts.flatten(1) }
    EXTRACT_COMBINE = lambda do |parts|
      [parts.all?(&:first), parts.sum { |(_, count)| count }]
    end

    def initialize(payloads, options, root)
      @payloads = payloads.to_a
      @options = options
      @root = root
      @runner = OperationRunner.new(options.iterations)
      @workers = [options.workers, @payloads.length].min
    end

    def run
      @options.archives.flat_map { |format| benchmark_format(format) }
    end

    private

    def benchmark_format(format)
      workspace = ArchiveWorkspace.new(format, @root, @payloads)
      archives = workspace.archive_paths
      [create_row(format, workspace), extract_row(format, workspace, archives)]
    end

    def create_row(format, workspace)
      serial_work = lambda do
        tasks = workspace.creation_tasks
        Support.serial_call(:archive_create, [tasks, format])
      end
      parallel_work = lambda do
        tasks = workspace.creation_tasks
        CREATE_COMBINE.call(
          Support.parallel_call(:archive_create, [tasks, format], @workers),
        )
      end
      samples, serial, parallel = @runner.run(serial_work, parallel_work)
      consistent = archived_payloads?(serial, format) &&
        archived_payloads?(parallel, format)
      Rows.build(context(format, "create"), samples, consistent)
    end

    def archived_payloads?(archives, format)
      return false unless archives.length == @payloads.length

      archives.zip(@payloads).all? do |archive, payload|
        Omnizip.read_from_archive(archive, ENTRY_NAME, format: format.to_sym) ==
          payload
      end
    end

    def extract_row(format, workspace, archives)
      serial_work = lambda do
        tasks = workspace.extraction_tasks(archives, @payloads)
        Support.serial_call(:archive_extract, [tasks, format])
      end
      parallel_work = lambda do
        tasks = workspace.extraction_tasks(archives, @payloads)
        EXTRACT_COMBINE.call(
          Support.parallel_call(:archive_extract, [tasks, format], @workers),
        )
      end
      samples, serial, parallel = @runner.run(serial_work, parallel_work)
      consistent = serial[0] && serial == parallel &&
        serial[1] == @payloads.length
      Rows.build(context(format, "extract"), samples, consistent)
    end

    def context(format, operation)
      { "suite" => "archive", "target" => format,
        "operation" => operation, "workers" => @workers,
        "tasks" => @payloads.length, "payload_bytes" => @options.size }
    end
  end

  # Untimed warm-up: loads constants/handlers and creates one Ractor so
  # the first timed sample does not pay one-off loading cost.
  class Warmup
    def initialize(options, root)
      @options = options
      @root = root
    end

    def run
      payloads = Payloads.new(1, 1024).to_a
      @options.codecs.each { |codec| warm_codec(payloads, codec) }
      @options.archives.each { |format| warm_archive(format, payloads) }
      nil
    end

    private

    def warm_codec(payloads, codec)
      compressed = Workers.codec_compress([payloads, codec])
      Workers.codec_decompress([[[compressed[0], payloads[0]]], codec])
      Support.parallel_call(:codec_compress, [payloads, codec], 1)
    end

    def warm_archive(format, payloads)
      dir = File.join(@root, "warmup", format)
      FileUtils.mkdir_p(dir)
      src = File.join(dir, ENTRY_NAME)
      File.binwrite(src, payloads[0])
      archive = File.join(dir, "a.#{format}")
      Omnizip.compress_file(src, archive, format: format.to_sym)
      Omnizip.extract_archive(archive, File.join(dir, "out"),
                              format: format.to_sym)
      task = [[archive, File.join(dir, "out2"), payloads[0]]]
      Support.parallel_call(:archive_extract, [task, format], 1)
    end
  end

  # Collects and prints/writes benchmark results.
  class Reporter
    def initialize(options, environment, rows)
      @options = options
      @environment = environment
      @rows = rows
    end

    def print_report
      puts environment_lines
      puts ""
      puts table_header
      @rows.each { |row| puts format_row(row) }
    end

    def write_json(path)
      return unless path

      payload = {
        "environment" => @environment,
        "options" => options_hash,
        "results" => @rows,
      }
      File.write(path, "#{JSON.pretty_generate(payload)}\n")
    end

    private

    def environment_lines
      env = @environment
      [
        "Omnizip Ractor benchmark",
        "  ruby: #{env['ruby_description']}",
        "  engine: #{env['ruby_engine']} / #{env['platform']}",
        "  processors: #{env['processors']}; workers: #{@options.workers}",
        "  payloads: #{@options.payloads} x #{@options.size} bytes; " \
        "iterations: #{@options.iterations}",
        "  rust cdylib: #{env['rust_cdylib']}; " \
        "native formats/extraction: " \
        "#{env['native_formats']}/#{env['native_extraction']}",
        "  Omnizip #{env['omnizip_version']}",
      ]
    end

    def table_header
      "suite    target   operation   work   serial_s " \
        "parallel_s  speedup consistent"
    end

    def format_row(row)
      speedup = row["speedup"] || 0.0
      format("%-8s %-8s %-10s %5d %10.4f %10.4f %7.2fx %s",
             row["suite"], row["target"], row["operation"],
             row["workers"], row["serial_seconds"],
             row["parallel_seconds"], speedup, row["consistent"])
    end

    def options_hash
      { "workers" => @options.workers, "payloads" => @options.payloads,
        "size" => @options.size, "iterations" => @options.iterations,
        "codecs" => @options.codecs, "archives" => @options.archives }
    end
  end

  # Top-level orchestration.
  module Runner
    module_function

    def run(argv)
      options = Options.new(argv)
      environment = environment_info
      warm(options)
      Omnizip.preload_for_ractor!
      Dir.mktmpdir("omnizip-ractor-bench") do |root|
        rows = run_rows(options, root)
        reporter = Reporter.new(options, environment, rows)
        reporter.print_report
        reporter.write_json(options.json_path)
      end
    end

    def warm(options)
      options.codecs.each do |codec|
        Workers.codec_class(codec) unless codec == "gzip"
      end
      Omnizip::Formats::Gzip if options.codecs.include?("gzip")
      options.archives.each { |format| Omnizip::ArchiveHandler.for(format.to_sym) }
    end

    def run_rows(options, root)
      Warmup.new(options, root).run
      payloads = Payloads.new(options.payloads, options.size)
      CodecBenchmark.new(payloads, options).run +
        ArchiveBenchmark.new(payloads, options, root).run
    end

    def environment_info
      {
        "ruby_version" => RUBY_VERSION,
        "ruby_description" => RUBY_DESCRIPTION,
        "ruby_engine" => RUBY_ENGINE,
        "platform" => RUBY_PLATFORM,
        "processors" => Etc.nprocessors,
        "ractor_local_gc" =>
          (RUBY_VERSION.split(".").map(&:to_i) <=> [4, 1]) >= 0,
        "omnizip_version" => Omnizip::VERSION,
        "rust_cdylib" => Omnizip::Implementations::Rust::Library.available?,
        "native_formats" => Omnizip::Formats::Native.available?,
        "native_extraction" => Omnizip::Extraction::Native.available?,
      }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  unless defined?(Ractor) && Ractor.respond_to?(:new)
    warn "Ractor is unavailable on #{RUBY_ENGINE} #{RUBY_VERSION}; " \
         "run benchmark/ractor_benchmark.rb on CRuby with Ractor support."
    exit 1
  end

  RactorBench::Runner.run(ARGV)
end
