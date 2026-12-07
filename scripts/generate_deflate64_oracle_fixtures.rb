# frozen_string_literal: true

# Regenerates the Deflate64 oracle fixtures under
# spec/fixtures/deflate64/.
#
# The specs assert against these frozen bytes, so CI never needs the
# 7-Zip oracle. Each fixture is the raw ZIP member payload (the bytes
# that follow a local file header), not a whole archive: the codec
# under test consumes exactly that stream.
#
# Regenerate with:
#
#   bundle exec ruby scripts/generate_deflate64_oracle_fixtures.rb
#
# The script FAILS unless the local `7zz` oracle validates every
# generated archive, and unless Omnizip's own decoder reproduces each
# plaintext byte-for-byte.
#
# Why the two handcrafted streams: 7-Zip's writer picks STORE for an
# empty file and never emits length code 285 (its tokenizer caps
# matches at 258), so those two wire shapes cannot come out of the
# oracle. They are built directly, then wrapped in a method-9 ZIP and
# validated by the same 7zz oracle.

require "digest"
require "fileutils"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
DEST = File.join(ROOT, "spec/fixtures/deflate64")
SEVEN_ZIP = ENV.fetch("SEVEN_ZIP", "7zz")

# 7-Zip's Deflate64 tables: code 285 carries 16 extra bits from base
# 0, i.e. length = 3 + extra (3..65_538).
def length_285_stream(extra)
  writer = BitWriter.new
  writer.put(1, 1)          # BFINAL
  writer.put(1, 2)          # BTYPE = fixed Huffman
  writer.code(0x71, 8)      # literal 'A'
  writer.code(0xC5, 8)      # length code 285
  writer.put(extra, 16)     # 16 extra bits: length - 3
  writer.code(0, 5)         # distance code 0 => distance 1
  writer.code(0, 7)         # end of block
  writer.finish
end

def empty_stream
  writer = BitWriter.new
  writer.put(1, 1)          # BFINAL
  writer.put(1, 2)          # BTYPE = fixed Huffman
  writer.code(0, 7)         # end of block
  writer.finish
end

# Minimal LSB-first bit writer for the handcrafted fixed blocks.
class BitWriter
  def initialize
    @bytes = +"".b
    @accumulator = 0
    @bits = 0
  end

  def put(value, count)
    count.times { |index| push((value >> index) & 1) }
  end

  def code(code, length)
    (length - 1).downto(0) { |index| push((code >> index) & 1) }
  end

  def finish
    @bytes << @accumulator if @bits.positive?
    @bytes
  end

  private

  def push(bit)
    @accumulator |= bit << @bits
    @bits += 1
    flush if @bits == 8
  end

  def flush
    @bytes << @accumulator
    @accumulator = 0
    @bits = 0
  end
end

def sh!(*cmd)
  system(*cmd) or abort("FAILED: #{cmd.join(' ')}")
end

def sha256(data)
  Digest::SHA256.hexdigest(data)
end

# Run 7zz on a method-9 ZIP and return the raw member bytes, or abort
# when the oracle did not use method 9 for this content.
def seven_zip_member(dir, name, data)
  plaintext = File.join(dir, name)
  File.binwrite(plaintext, data)
  archive = File.join(dir, "#{name}.zip")
  sh!(SEVEN_ZIP, "a", "-mm=Deflate64", "-tzip", archive, plaintext,
      out: File::NULL, err: File::NULL)
  sh!(SEVEN_ZIP, "t", archive, out: File::NULL, err: File::NULL)
  member = slice_member(File.binread(archive), name)
  abort("#{name}: oracle did not use method 9") unless member
  member
end

# Extract one member's local-header payload. Returns nil unless the
# entry is stored with ZIP method 9.
def slice_member(zip, name)
  offset = 0
  while (offset = zip.index("PK\x03\x04".b, offset))
    fields = zip[offset + 4, 26].unpack("vvvvvVVVvv")
    method = fields[2]
    csize = fields[6]
    nlen = fields[8]
    elen = fields[9]
    filename = zip[offset + 30, nlen]
    return zip[offset + 30 + nlen + elen, csize] if filename == name && method == 9

    offset += 4
  end
  nil
end

# Wrap a handcrafted method-9 payload in a ZIP and make 7zz extract it.
def validate_handcrafted(dir, name, stream, plaintext)
  archive = File.join(dir, "#{name}.zip")
  Omnizip::Formats::Zip::Writer.new(archive).tap do |writer|
    writer.add_precompressed_entry(
      filename: name,
      uncompressed_size: plaintext.bytesize,
      compressed_size: stream.bytesize,
      crc32: Omnizip::Checksums::Crc32.new
        .tap { |crc| crc.update(plaintext) }.finalize,
      compressed_data: stream,
    )
    writer.write_precompressed(
      compression_method: Omnizip::Formats::Zip::Constants::COMPRESSION_DEFLATE64,
    )
  end
  sh!(SEVEN_ZIP, "t", archive, out: File::NULL, err: File::NULL)
  outdir = File.join(dir, "x_#{name}")
  sh!(SEVEN_ZIP, "x", "-o#{outdir}", archive, out: File::NULL, err: File::NULL)
  extracted = File.binread(File.join(outdir, name))
  abort("#{name}: 7zz extraction mismatch") unless extracted == plaintext
end

SHAPES = [
  {
    file: "short_literal.d64",
    shape: "short literal text",
    plaintext: "The quick brown fox jumps over the lazy dog. " * 40,
  },
  {
    file: "distance_30.d64",
    shape: "random 40 KiB prefix repeated (distance code 30, stored blocks)",
    plaintext: proc { Random.new(30_001).bytes(40_000) * 2 },
  },
  {
    file: "distance_31.d64",
    shape: "random 60 KiB prefix repeated (distance code 31, stored blocks)",
    plaintext: proc { Random.new(31_001).bytes(60_000) * 2 },
  },
  {
    file: "empty.d64",
    shape: "empty input (final fixed block, EOB only)",
    plaintext: "",
    stream: proc { empty_stream },
  },
  {
    file: "length_285.d64",
    shape: "65_538-byte match (length code 285, 16 extra bits)",
    plaintext: "A" * 65_539,
    stream: proc { length_285_stream(65_535) },
  },
].freeze

abort("#{SEVEN_ZIP} oracle not available") unless system("#{SEVEN_ZIP} > /dev/null 2>&1")
require "omnizip"

FileUtils.mkdir_p(DEST)
manifest = [
  "# Deflate64 oracle fixtures — regenerated by scripts/generate_deflate64_oracle_fixtures.rb",
  "# (each file is a raw ZIP method-9 member payload; 7zz validated at generation time)",
  "generated: \"#{Time.now.utc.iso8601}\"",
  "oracle: #{`#{SEVEN_ZIP} 2>&1`.lines.map(&:strip).reject(&:empty?).first.inspect}",
  "fixtures:",
]

SHAPES.each do |shape|
  puts "== #{shape[:file]}"
  plaintext = shape[:plaintext].respond_to?(:call) ? shape[:plaintext].call : shape[:plaintext]
  stream = Dir.mktmpdir("deflate64_oracle") do |dir|
    if shape[:stream]
      built = shape[:stream].call
      validate_handcrafted(dir, shape[:file], built, plaintext)
      built
    else
      seven_zip_member(dir, shape[:file], plaintext)
    end
  end

  decoded = Omnizip::Algorithms::Deflate64.decompress(stream)
  abort("#{shape[:file]}: Omnizip decoded a different plaintext") unless decoded == plaintext

  File.binwrite(File.join(DEST, shape[:file]), stream)
  manifest << "  - file: #{shape[:file]}"
  manifest << "    shape: #{shape[:shape].inspect}"
  manifest << "    plaintext_size: #{plaintext.bytesize}"
  manifest << "    plaintext_sha256: #{sha256(plaintext)}"
  manifest << "    compressed_size: #{stream.bytesize}"
  puts "   #{stream.bytesize} bytes (#{plaintext.bytesize} plaintext)"
end

File.write(File.join(DEST, "MANIFEST.yml"), "#{manifest.join("\n")}\n")
puts "done -> #{DEST}"
