# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe "Rust extension installation" do
  %w[formats extraction].each do |name|
    describe "#{name}_native" do
      let(:extconf) do
        File.expand_path("../../ext/#{name}_native/extconf.rb", __dir__)
      end
      let(:native) { "OMNIZIP_#{name.upcase}_NATIVE" }
      let(:env) do
        {
          native => nil,
          "OMNIZIP_#{name.upcase}_PURE_RUBY" => nil,
          "CARGO_BUILD_TARGET" => nil,
          "RUST_TARGET" => nil,
        }
      end

      def makefile(host_os = "mingw32")
        script = <<~RUBY
          require "mkmf"
          RbConfig::CONFIG["host_os"] = ARGV.shift
          def self.find_executable(*) = "cargo"
          load ARGV.shift
        RUBY
        Dir.mktmpdir("extconf", __dir__) do |dir|
          env["CARGO_HOME"] = dir
          output, status = Open3.capture2e(env, RbConfig.ruby, "-e", script,
                                           host_os, extconf, chdir: dir)
          expect(status).to be_success, output
          File.read(File.join(dir, "Makefile"))
        end
      end

      it "installs without compiling when Cargo has no configured MinGW target" do
        expect(makefile.lines.map(&:strip)).to eq(%w[all: install: clean:])
      end

      it "skips an incompatible MSVC target on MinGW" do
        env["CARGO_BUILD_TARGET"] = "x86_64-pc-windows-msvc"
        expect(makefile.lines.map(&:strip)).to eq(%w[all: install: clean:])
      end

      it "builds for a configured GNU target on MinGW" do
        env["RUST_TARGET"] = "x86_64-pc-windows-gnu"
        expect(makefile).to include("x86_64-pc-windows-gnu", "--target")
      end

      it "preserves the ARM64 MinGW target used for platform gems" do
        env["CARGO_BUILD_TARGET"] = "aarch64-pc-windows-gnullvm"
        expect(makefile("mingw-ucrt")).to include("aarch64-pc-windows-gnullvm")
      end

      it "honors a forced native build on MinGW" do
        env[native] = "1"
        expect(makefile).to include("RB_SYS_CARGO_PROFILE")
      end

      it "still builds by default on Linux" do
        expect(makefile("linux")).to include("RB_SYS_CARGO_PROFILE")
      end
    end
  end
end
