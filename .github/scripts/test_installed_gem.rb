# frozen_string_literal: true

# Installed-gem smoke gate for platform gems (runs after
# `gem install pkg/omnizip-*-<platform>.gem` on a matching runner).
#
# Asserts the distribution invariants:
#   1. the vendored cdylib loads with ZERO compilation (no cargo, no
#      sibling checkout, no ENV pointing anywhere);
#   2. the codec tier round-trips;
#   3. the archive tier (ArchHandle) lists and reads entries;
#   4. Cabriolet and Excavate are exposed (Omnizip::* aliases and the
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

# Bundled Cabriolet / Excavate namespaces.
abort "FAIL: Omnizip::Cabriolet alias" unless Omnizip::Cabriolet.equal?(::Cabriolet)
abort "FAIL: Omnizip::Excavate alias" unless Omnizip::Excavate.equal?(::Excavate)
puts "cabriolet #{Cabriolet::VERSION}, excavate #{Excavate::VERSION}"

if RUBY_ENGINE == "ruby"
  abort "FAIL: Cabriolet::Native unavailable — extension not precompiled" unless Cabriolet::Native.available?
  abort "FAIL: Excavate::Native unavailable — extension not precompiled" unless Excavate::Native.available?
  puts "native engines available: cabriolet, excavate"
end

# Cabriolet CAB write -> read round trip.
Dir.mktmpdir do |dir|
  entries = %w[a.txt sub/b.txt]
  entries.each do |rel|
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "cabriolet smoke: #{rel}\n" * 4)
  end
  cab_path = File.join(dir, "smoke.cab")
  compressor = Cabriolet::CAB::Compressor.new
  entries.each { |rel| compressor.add_file(File.join(dir, rel), rel) }
  compressor.generate(cab_path)

  decompressor = Cabriolet::CAB::Decompressor.new
  cabinet = decompressor.open(cab_path)
  abort "FAIL: cabinet files: #{cabinet.files.length}" unless cabinet.files.length == entries.length
  out_dir = File.join(dir, "out")
  decompressor.extract_all(cabinet, out_dir)
  entries.each do |rel|
    expected = File.binread(File.join(dir, rel))
    actual = File.binread(File.join(out_dir, rel))
    abort "FAIL: cabriolet content mismatch for #{rel}" unless actual == expected
  end
end

# Excavate zip extraction round trip.
Dir.mktmpdir do |dir|
  entries = %w[a.txt sub/b.txt]
  entries.each do |rel|
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "excavate smoke: #{rel}\n" * 4)
  end
  zip_path = File.join(dir, "smoke.zip")
  require "omnizip"
  Omnizip::Zip::File.create(zip_path) do |zip|
    entries.each { |rel| zip.add(rel, File.join(dir, rel)) }
    zip.commit
  end

  Dir.mktmpdir do |out|
    Excavate::Archive.new(zip_path).extract(out)
    entries.each do |rel|
      expected = File.binread(File.join(dir, rel))
      actual = File.binread(File.join(out, rel))
      abort "FAIL: excavate content mismatch for #{rel}" unless actual == expected
    end
  end
end
puts "cabriolet + excavate round trips OK"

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
