# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "Omnizip::Formats native writers" do
  before do
    skip "the native extension is not built" unless Omnizip::Formats::Native.available?
  end

  # Run a block with the pure-Ruby tier forced, returning its value.
  def pure_ruby
    ENV["OMNIZIP_MICROSOFT_PURE_RUBY"] = "1"
    yield
  ensure
    ENV.delete("OMNIZIP_MICROSOFT_PURE_RUBY")
  end

  it "writes a byte-identical MSZIP cabinet to the pure-Ruby compressor" do
    Dir.mktmpdir do |dir|
      source = File.join(dir, "a.txt")
      File.binwrite(source, "cab writer parity\n" * 50)
      native_out = File.join(dir, "native.cab")
      ruby_out = File.join(dir, "ruby.cab")

      native = Omnizip::Formats::CAB::Compressor.new
      native.add_file(source, "a.txt")
      native.generate(native_out, compression: :mszip, set_id: 0x1234)

      pure_ruby do
        ruby = Omnizip::Formats::CAB::Compressor.new
        ruby.add_file(source, "a.txt")
        ruby.generate(ruby_out, compression: :mszip, set_id: 0x1234)
      end

      expect(File.binread(native_out)).to eq(File.binread(ruby_out))
    end
  end

  it "writes a byte-identical CHM to the pure-Ruby compressor" do
    Dir.mktmpdir do |dir|
      html = File.join(dir, "index.html")
      bin = File.join(dir, "image.bin")
      File.write(html, "<html><body>Hello CHM</body></html>" * 5)
      File.binwrite(bin, "\x89PNG\r\n\x1A\n#{"abc" * 100}")
      native_out = File.join(dir, "native.chm")
      ruby_out = File.join(dir, "ruby.chm")

      build = lambda do |out|
        compressor = Omnizip::Formats::CHM::Compressor.new
        compressor.add_file(html, "/index.html", section: :compressed)
        compressor.add_file(bin, "/image.bin", section: :uncompressed)
        compressor.generate(out, timestamp: 1_700_000_000,
                                 language_id: 0x0409, window_bits: 16)
      end
      build.call(native_out)
      pure_ruby { build.call(ruby_out) }

      expect(File.binread(native_out)).to eq(File.binread(ruby_out))
    end
  end

  it "writes a readable LIT through the native writer" do
    Dir.mktmpdir do |dir|
      source = File.join(dir, "a.txt")
      File.write(source, "hello lit")
      out = File.join(dir, "native.lit")
      compressor = Omnizip::Formats::LIT::Compressor.new
      compressor.add_file(source, "a.txt")
      compressor.generate(out)

      lit = Omnizip::Formats::Native::Lit.parse(File.binread(out))
      expect(lit.files(true).any? { |f| f["internal_name"] == "a.txt" }).to be(true)
      expect(lit.extract("a.txt")).to eq("hello lit")
    end
  end

  it "writes byte-identical QuickHelp and WinHelp files to the pure-Ruby compressors" do
    Dir.mktmpdir do |dir|
      source = File.join(dir, "topic.txt")
      File.write(source, "topic one\nsecond line\n")
      native_hlp = File.join(dir, "native.hlp")
      ruby_hlp = File.join(dir, "ruby.hlp")

      quickhelp = lambda do |out|
        compressor = Omnizip::Formats::HLP::QuickHelp::Compressor.new
        compressor.add_file(source, "topic_one", compress: true)
        compressor.add_data("topic two\n", "topic_two", compress: false)
        compressor.generate(out, version: 2, database_name: "qhparity",
                                 control_character: 0x3A, case_sensitive: false)
      end
      quickhelp.call(native_hlp)
      pure_ruby { quickhelp.call(ruby_hlp) }
      expect(File.binread(native_hlp)).to eq(File.binread(ruby_hlp))

      native_whl = File.join(dir, "native_win.hlp")
      ruby_whl = File.join(dir, "ruby_win.hlp")
      winhelp = lambda do |out|
        compressor = Omnizip::Formats::HLP::WinHelp::Compressor.new
        compressor.add_system_file(title: "Parity", copyright: "(c) test",
                                   contents: "contents.hlp")
        compressor.add_topic_file(["topic one", "topic two"], compress: true)
        compressor.generate(out, version: :winhelp4)
      end
      winhelp.call(native_whl)
      pure_ruby { winhelp.call(ruby_whl) }
      expect(File.binread(native_whl)).to eq(File.binread(ruby_whl))
    end
  end

  it "writes byte-identical SZDD and KWAJ files to the pure-Ruby compressors" do
    Dir.mktmpdir do |dir|
      data = "szdd parity payload " * 20
      native_szdd = File.join(dir, "native.szdd")
      ruby_szdd = File.join(dir, "ruby.szdd")
      szdd = lambda do |out|
        compressor = Omnizip::Formats::SZDD::Compressor.new
        compressor.compress_data(data, out, format: :normal, missing_char: "t")
      end
      szdd.call(native_szdd)
      pure_ruby { szdd.call(ruby_szdd) }
      expect(File.binread(native_szdd)).to eq(File.binread(ruby_szdd))

      native_kwaj = File.join(dir, "native.kwj")
      ruby_kwaj = File.join(dir, "ruby.kwj")
      kwaj = lambda do |out|
        compressor = Omnizip::Formats::KWAJ::Compressor.new
        compressor.compress_data(data, out, compression: :szdd,
                                            include_length: true,
                                            filename: "test.txt",
                                            extra_data: "extra")
      end
      kwaj.call(native_kwaj)
      pure_ruby { kwaj.call(ruby_kwaj) }
      expect(File.binread(native_kwaj)).to eq(File.binread(ruby_kwaj))
    end
  end
end
