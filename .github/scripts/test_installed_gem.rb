# frozen_string_literal: true

# Installed-gem smoke gate for platform gems (runs after
# `gem install pkg/omnizip-*-<platform>.gem` on a matching runner).
#
# Asserts the distribution invariants:
#   1. the vendored cdylib loads with ZERO compilation (no cargo, no
#      sibling checkout, no ENV pointing anywhere);
#   2. the codec tier round-trips;
#   3. the archive tier (ArchHandle) lists and reads entries;
#   4. Omnizip::Formats and Omnizip::Extraction are exposed
#      top-level modules) and their basic round trips work;
#   5. on CRuby the magnus extensions are precompiled and available;
#   6. the same installed gem still works pure-Ruby with the tier
#      force-disabled (OMNIZIP_NO_RUST=1) — JRuby-grade safety.
abort "FAIL: omnizip did not load" unless require "omnizip"

require "fileutils"
require "rbconfig"
require "tempfile"
require "tmpdir"

lib = Omnizip::Implementations::Rust::Library
instance = lib.instance
abort "FAIL: cdylib did not load from the installed gem" if instance.nil?

version = lib.dylib_version
abort "FAIL: ozip_version symbol missing — dylib predates the platform-gem contract" if version.nil?
layer = lib.binding_layer
abort "FAIL: unknown binding layer" if layer.nil?
puts "omnizip #{Omnizip::VERSION} + rust cdylib #{version} (#{RUBY_PLATFORM}, #{layer} layer)"
# NOTE: no engine→layer assertion here — JRuby 10 ships a working
# Fiddle, so the default layer on a JVM may legitimately be either.
# CI proves the ffi binding separately with a forced
# OMNIZIP_BINDING=ffi pass whose output must contain
# "SMOKE OK (ffi layer)".

data = "omnizip platform-gem smoke " * 2000
enc = instance.compress("zlib", data, 6)
abort "FAIL: zlib tier compress" if enc.nil? || enc.bytesize.zero?
abort "FAIL: zlib tier round-trip" unless instance.decompress("zlib", enc, data.bytesize) == data

zip_path = File.join(Dir.tmpdir, "omnizip-smoke-#{Process.pid}.zip")
Omnizip::Zip::File.open(zip_path, create: true) do |z|
  z.send(:add_data, "smoke.txt", data)
end
names = Omnizip::Backends.archive_entry_names(zip_path)
abort "FAIL: archive tier names: #{names.inspect}" unless names == ["smoke.txt"]
entry = Omnizip::Backends.archive_read_entry(zip_path, "smoke.txt")
abort "FAIL: archive tier read_entry" unless entry == data
File.delete(zip_path)

# Bundled Microsoft / Nested namespaces.
abort "FAIL: Omnizip::Formats::CAB missing" unless defined?(Omnizip::Formats::CAB)
abort "FAIL: Omnizip::Extraction::Archive missing" unless defined?(Omnizip::Extraction::Archive)
abort "FAIL: legacy ::Cabriolet constant still defined" if defined?(::Cabriolet)
abort "FAIL: legacy ::Excavate constant still defined" if defined?(::Excavate)
puts "microsoft #{Omnizip::Formats::VERSION}, nested #{Omnizip::Extraction::VERSION}"

if RUBY_ENGINE == "ruby"
  # The native engines are asserted strictly exactly when this gem is
  # expected to carry a loadable bundle for the running Ruby:
  #   - a platform gem ships one bundle per ABI under lib/omnizip/{formats,
  #     extraction}/<major.minor>/ (the cross-gem set is 3.2–4.0; a Ruby
  #     outside that set legitimately falls back to the pure-Ruby readers);
  #   - the source (ruby platform) gem compiled its extension at install.
  # A pre-release Ruby (preview/dev/rc) is never ABI-stable, so a bundle
  # built for another preview is reported, not asserted (#236).
  spec = Gem::Specification.find_by_name("omnizip")
  abi = RUBY_VERSION.split(".")[0, 2].join(".")
  precompiled_abi = Dir.exist?(File.join(spec.full_gem_path, "lib", "omnizip", "formats", abi))
  compiled_at_install = !spec.extensions.empty?
  pre_release = RUBY_DESCRIPTION.match?(/preview|dev|rc\d/i)
  available = Omnizip::Formats::Native.available? && Omnizip::Extraction::Native.available?
  if (precompiled_abi || compiled_at_install) && !pre_release
    abort "FAIL: Omnizip::Formats::Native unavailable — extension not precompiled" unless Omnizip::Formats::Native.available?
    abort "FAIL: Omnizip::Extraction::Native unavailable — extension not precompiled" unless Omnizip::Extraction::Native.available?
    puts "native engines available: microsoft, nested"
  else
    reason = if pre_release
               "pre-release Ruby #{RUBY_VERSION}"
             else
               "no precompiled #{abi} bundle in this gem"
             end
    puts "native engines: #{available ? "available" : "unavailable"} (#{reason}; pure-Ruby readers carry the tier)"
  end
end

# Microsoft CAB write -> read round trip.
Dir.mktmpdir do |dir|
  entries = %w[a.txt sub/b.txt]
  entries.each do |rel|
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "microsoft smoke: #{rel}\n" * 4)
  end
  cab_path = File.join(dir, "smoke.cab")
  compressor = Omnizip::Formats::CAB::Compressor.new
  entries.each { |rel| compressor.add_file(File.join(dir, rel), rel) }
  compressor.generate(cab_path)

  decompressor = Omnizip::Formats::CAB::Decompressor.new
  cabinet = decompressor.open(cab_path)
  abort "FAIL: cabinet files: #{cabinet.files.length}" unless cabinet.files.length == entries.length
  out_dir = File.join(dir, "out")
  decompressor.extract_all(cabinet, out_dir)
  entries.each do |rel|
    expected = File.binread(File.join(dir, rel))
    actual = File.binread(File.join(out_dir, rel))
    abort "FAIL: microsoft content mismatch for #{rel}" unless actual == expected
  end
end

# Nested zip extraction round trip.
Dir.mktmpdir do |dir|
  entries = %w[a.txt sub/b.txt]
  entries.each do |rel|
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "nested smoke: #{rel}\n" * 4)
  end
  zip_path = File.join(dir, "smoke.zip")
  require "omnizip"
  Omnizip::Zip::File.create(zip_path) do |zip|
    entries.each { |rel| zip.add(rel, File.join(dir, rel)) }
    zip.commit
  end

  Dir.mktmpdir do |out|
    Omnizip::Extraction::Archive.new(zip_path).extract(out)
    entries.each do |rel|
      expected = File.binread(File.join(dir, rel))
      actual = File.binread(File.join(out, rel))
      abort "FAIL: nested content mismatch for #{rel}" unless actual == expected
    end
  end
end
puts "microsoft + nested round trips OK"

pure = system(
  { "OMNIZIP_NO_RUST" => "1" },
  RbConfig.ruby, "-e",
  'require "omnizip"; ' \
  'data = "pure ruby fallback " * 1000; ' \
  "compressed = Omnizip::Algorithms::Deflate.compress(data); " \
  'abort "FAIL: pure-ruby round-trip diverged" unless Omnizip::Algorithms::Deflate.decompress(compressed) == data; ' \
  'puts "pure-ruby path OK"'
)
abort "FAIL: pure-ruby path with OMNIZIP_NO_RUST=1" unless pure

puts "SMOKE OK (#{layer} layer)"
