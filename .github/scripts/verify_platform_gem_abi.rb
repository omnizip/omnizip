#!/usr/bin/env ruby
# frozen_string_literal: true

# Verifies the INSTALLED omnizip gem against the running Ruby:
#
#   1. the precompiled native extension bundles exist for this Ruby's ABI
#      (strict when OMNIZIP_EXPECT_PRECOMPILED_ABI=1, as set by the
#      platform-gem smoke jobs) and load (Formats::Native,
#      Extraction::Native);
#   2. the vendored Rust cdylib loads and compresses through the ffi
#      binding layer;
#   3. Ruby 4.0/4.1 run a Ractor parallel smoke through Ractor::Port
#      (Ractor#value/take on older CRuby); the Windows Ruby 3.4
#      combination is skipped for the same reason as the RSpec suite;
#   4. engines without Ractor (JRuby, TruffleRuby) take the documented
#      pure-Ruby/thread fallback and report it instead of failing.
#
# Run after installing the gem on a matching runner:
#   ruby .github/scripts/verify_platform_gem_abi.rb
# Source gems compile their extensions at install and pass without the
# strict env var; platform gems are checked strictly in CI.

abort "FAIL: omnizip did not load" unless require "omnizip"

# Installed-gem platform-gem ABI and Ractor runtime verification.
module PlatformGemAbiCheck
  NAMESPACES = %i[formats extraction].freeze
  BINARY_SUFFIXES = %w[.so .bundle .dll].freeze

  module_function

  def run
    print_header
    verify_cdylib
    if RUBY_ENGINE == "ruby"
      verify_ruby_native_abi
      verify_ractor
    else
      verify_no_ractor_fallback
    end
    puts "PLATFORM GEM ABI CHECK OK"
  end

  def print_header
    puts "ruby #{RUBY_VERSION} (#{RUBY_ENGINE}) abi=#{abi} " \
         "platform=#{RUBY_PLATFORM}"
    puts "gem #{gem_spec.full_name} platform=#{gem_spec.platform}"
  end

  def gem_spec
    @gem_spec ||= Gem::Specification.find_by_name("omnizip")
  end

  def abi
    @abi ||= RUBY_VERSION.split(".")[0, 2].join(".")
  end

  def verify_cdylib
    lib = Omnizip::Implementations::Rust::Library
    instance = lib.instance
    abort "FAIL: Rust cdylib did not load" if instance.nil?
    unless lib.binding_layer == "ffi"
      abort "FAIL: binding layer is #{lib.binding_layer.inspect}, " \
            "expected \"ffi\""
    end
    version = lib.dylib_version
    abort "FAIL: dylib version symbol missing" if version.nil?

    data = "platform gem abi check " * 200
    blob = instance.compress("zlib", data, 6)
    unless instance.decompress("zlib", blob, data.bytesize) == data
      abort "FAIL: cdylib zlib round-trip"
    end
    puts "cdylib #{version} ffi ok"
  end

  def verify_ruby_native_abi
    strict = ENV["OMNIZIP_EXPECT_PRECOMPILED_ABI"] == "1"
    bundles = NAMESPACES.to_h { |ns| [ns, abi_bundle?(ns)] }
    puts "precompiled #{abi} bundles: " \
         "#{bundles.map { |ns, ok| "#{ns}=#{ok}" }.join(', ')}"
    verify_bundle_presence(bundles, strict)
    verify_native_engines(bundles, strict)
  end

  def abi_bundle?(namespace)
    dir = File.join(gem_spec.full_gem_path, "lib", "omnizip",
                    namespace.to_s, abi)
    return false unless Dir.exist?(dir)

    Dir.children(dir).any? do |name|
      BINARY_SUFFIXES.any? { |suffix| name.end_with?(suffix) }
    end
  end

  def verify_bundle_presence(bundles, strict)
    return unless strict

    bundles.each do |namespace, present|
      next if present

      abort "FAIL: platform gem has no native #{namespace} bundle for " \
            "Ruby ABI #{abi} (#{gem_spec.full_name})"
    end
  end

  def verify_native_engines(bundles, strict)
    formats = Omnizip::Formats::Native.available?
    extraction = Omnizip::Extraction::Native.available?
    any_bundle = bundles.value?(true)
    pre_release = RUBY_DESCRIPTION.match?(/preview|dev|rc\d/i)
    expected = strict || (any_bundle && !pre_release)
    if expected && !(formats && extraction)
      abort "FAIL: native engines unavailable " \
            "(formats=#{formats}, extraction=#{extraction})"
    end
    puts "native engines: formats=#{formats} extraction=#{extraction}"
  end

  def verify_ractor
    unless defined?(Ractor) && Ractor.respond_to?(:new)
      verify_no_ractor_fallback
      return
    end
    if skip_ractor_smoke?
      puts "ractor smoke skipped (platform/environment gate)"
      return
    end

    # Ruby 3.3 workers cannot autoload code; Ruby 3.4+ can.
    if Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4")
      Omnizip.preload_for_ractor!
    end
    payload = Ractor.make_shareable("platform gem ractor " * 100)
    expected = Omnizip::Algorithms::Deflate.compress(payload)
    workers = 2
    results = Array.new(workers) { run_ractor_worker(payload) }
    check_ractor_results(results, expected)
    mode = defined?(Ractor::Port) ? "Ractor::Port" : "Ractor#value"
    puts "ractor parallel smoke ok (#{mode}, #{workers} workers)"
  end

  def skip_ractor_smoke?
    return true if ENV["OMNIZIP_SKIP_RACTOR_SMOKE"] == "1"

    Gem.win_platform? && RUBY_VERSION.start_with?("3.4.")
  end

  def run_ractor_worker(payload)
    if defined?(Ractor::Port)
      run_port_worker(payload)
    else
      run_value_worker(payload)
    end
  end

  def run_port_worker(payload)
    port = Ractor::Port.new
    worker = Ractor.new(port, payload) do |out, data|
      blob = Omnizip::Algorithms::Deflate.compress(data)
      out << [blob, Omnizip::Algorithms::Deflate.decompress(blob) == data]
    end
    result = port.receive
    worker.join
    port.close
    result
  end

  def run_value_worker(payload)
    worker = Ractor.new(payload) do |data|
      blob = Omnizip::Algorithms::Deflate.compress(data)
      [blob, Omnizip::Algorithms::Deflate.decompress(blob) == data]
    end
    worker.respond_to?(:value) ? worker.value : worker.take
  end

  def check_ractor_results(results, expected)
    results.each do |blob, ok|
      abort "FAIL: Ractor round-trip failed" unless ok
      abort "FAIL: Ractor output differed from main Ractor" unless blob == expected
    end
  end

  def verify_no_ractor_fallback
    puts "no Ractor API on #{RUBY_ENGINE}; running fallback smoke"
    data = "no ractor fallback " * 1000
    blob = Omnizip::Algorithms::Deflate.compress(data)
    unless Omnizip::Algorithms::Deflate.decompress(blob) == data
      abort "FAIL: pure-Ruby Deflate round-trip"
    end
    puts "no-Ractor fallback round-trip ok"
  end
end

PlatformGemAbiCheck.run if $PROGRAM_NAME == __FILE__
