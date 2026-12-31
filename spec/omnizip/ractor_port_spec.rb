# frozen_string_literal: true

require "spec_helper"

# Ractor::Port is the Ruby 4.0+ message channel between Ractors (it
# replaces Ractor#take for new code). Ruby 3.3/3.4 keep the value/take
# path; JRuby and TruffleRuby have no Ractor API and skip every example.
RSpec.describe "Ractor::Port compatibility" do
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

  it "delivers a worker result through Ractor#value, with or without Port" do
    worker = Ractor.new do
      payload = "ractor value payload " * 80
      blob = Omnizip::Algorithms::Deflate.compress(payload)
      [blob, Omnizip::Algorithms::Deflate.decompress(blob) == payload]
    end
    blob, ok = ractor_value(worker)

    expect(ok).to be(true)
    expect(blob).to eq(
      Omnizip::Algorithms::Deflate.compress("ractor value payload " * 80),
    )
  end

  it "exchanges messages with a worker Ractor through Ractor::Port" do
    skip "Ractor::Port requires Ruby 4.0+" unless defined?(Ractor::Port)

    port = Ractor::Port.new
    worker = Ractor.new(port) do |out|
      payload = "ractor port payload " * 80
      blob = Omnizip::Algorithms::Deflate.compress(payload)
      out << [blob.bytesize,
              Omnizip::Algorithms::Deflate.decompress(blob) == payload]
    end

    size, ok = port.receive
    worker.join
    port.close

    expect(ok).to be(true)
    expect(size).to be > 0
    expect(port).to be_closed
  end

  it "collects parallel worker results from per-worker ports" do
    skip "Ractor::Port requires Ruby 4.0+" unless defined?(Ractor::Port)

    ports = Array.new(2) { Ractor::Port.new }
    workers = ports.map do |port|
      Ractor.new(port) do |out|
        payload = "parallel port worker " * 60
        blob = Omnizip::Algorithms::Deflate.compress(payload)
        out << (Omnizip::Algorithms::Deflate.decompress(blob) == payload)
      end
    end
    results = ports.map(&:receive)
    workers.each(&:join)
    ports.each(&:close)

    expect(results).to eq([true, true])
  end

  it "rejects sends and receives after a port is closed" do
    skip "Ractor::Port requires Ruby 4.0+" unless defined?(Ractor::Port)

    port = Ractor::Port.new
    port.close

    expect { port.send(:late) }.to raise_error(Ractor::ClosedError)
    expect { port.receive }.to raise_error(Ractor::ClosedError)
  end

  it "runs GC inside a worker Ractor while round-tripping data" do
    worker = Ractor.new do
      payload = "ractor gc payload " * 60
      blob = Omnizip::Algorithms::Deflate.compress(payload)
      GC.start
      Omnizip::Algorithms::Deflate.decompress(blob) == payload
    end

    expect(ractor_value(worker)).to be(true)
  end
end
