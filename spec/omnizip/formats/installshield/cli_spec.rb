# frozen_string_literal: true

require "spec_helper"
require "digest"
require "tmpdir"
require "fileutils"
require_relative "../support/installshield_fixture_builder"
require_relative "../support/stdout_capture"

RSpec.describe Omnizip::Formats::CLI do
  include StdoutCapture

  let(:dir) { Dir.mktmpdir("installshield-cli") }
  let(:cli) { described_class.new }
  let(:payload) { ("InstallShield command surface. " * 40).b }
  let(:header) do
    InstallShieldFixtureBuilder.build(
      dir,
      version: 5,
      directories: ["Program Files"],
      files: [
        { name: "readme.txt", data: "read me", compression: :stored, directory: 0 },
        { name: "app.exe", data: payload, compression: :mszip, directory: 0 },
      ],
      components: [{ name: "Default", file_groups: ["Program Files"] }],
      file_groups: [{ name: "Program Files", first_file: 0, last_file: 1 }],
    )
  end

  after { FileUtils.remove_entry(dir) }

  describe "format detection" do
    it "detects InstallShield from the ISc( signature" do
      expect(Omnizip::Formats::FormatDetector.detect(header)).to eq(:installshield)
    end

    it "detects InstallShield from an IO stream" do
      File.open(header, "rb") do |io|
        expect(Omnizip::Formats::FormatDetector.detect_from_io(io)).to eq(:installshield)
      end
    end

    it "maps the format to the InstallShield parser" do
      expect(Omnizip::Formats::FormatDetector.parser_for(header))
        .to eq(Omnizip::Formats::InstallShield::Parser)
    end

    it "registers the command handler" do
      expect(Omnizip::Formats::Commands::CommandRegistry.handler_for(:installshield))
        .to eq(Omnizip::Formats::InstallShield::CommandHandler)
    end
  end

  describe "#list" do
    it "prints the header version, components, file groups and files" do
      output, = capture_stdout { cli.list(header) }

      expect(output).to include("InstallShield Cabinet: #{header}")
      expect(output).to include("Header version: 5")
      expect(output).to include("Components: 1, File groups: 1, Files: 2")
      expect(output).to include("[0] Default")
      expect(output).to include("file group: Program Files")
      expect(output).to include("[0] Program Files (files 0..1)")
      expect(output).to include("Program Files\\readme.txt")
      expect(output).to include("Program Files\\app.exe")
      expect(output).to include("compressed")
    end

    it "honours an explicit format override" do
      output, = capture_stdout do
        cli.run_dispatcher(:list, header, format: "installshield")
      end

      expect(output).to include("InstallShield Cabinet")
    end
  end

  describe "#info" do
    it "prints detailed cabinet information" do
      output, = capture_stdout { cli.info(header) }

      expect(output).to include("InstallShield Cabinet Information")
      expect(output).to include("Header version: 5 (encoded 0x1005201)")
      expect(output).to include("Components: 1")
      expect(output).to include("File groups: 1")
      expect(output).to include("Files: 2")
      expect(output).to include("[0] Program Files")
      expect(output).to include("Compression: mszip")
      expect(output).to include("Volume: 1")
    end
  end

  describe "#test" do
    it "verifies every file and reports success" do
      output, = capture_stdout { cli.test(header) }

      expect(output).to include("Testing #{header}...")
      expect(output).to include("OK: All 2 files passed integrity check")
    end

    it "raises when a file fails verification" do
      bad_dir = File.join(dir, "bad")
      FileUtils.mkdir_p(bad_dir)
      bad = InstallShieldFixtureBuilder.build(
        bad_dir,
        version: 6,
        directories: [""],
        files: [
          {
            name: "bad.bin",
            data: "payload",
            compression: :stored,
            md5: Digest::MD5.digest("wrong"),
          },
        ],
      )

      expect { cli.test(bad) }
        .to raise_error(Omnizip::Formats::Error, /Integrity check failed/)
    end
  end

  describe "#extract" do
    it "extracts every file into the output directory" do
      output_dir = File.join(dir, "extracted")

      output, = capture_stdout { cli.extract(header, output_dir) }

      expect(output).to include("Extracted 2 file(s) to #{output_dir}")
      expect(File.binread(File.join(output_dir, "Program Files", "readme.txt")))
        .to eq("read me")
      expect(File.binread(File.join(output_dir, "Program Files", "app.exe")))
        .to eq(payload)
    end

    it "raises when a file cannot be extracted" do
      unsafe_dir = File.join(dir, "unsafe")
      FileUtils.mkdir_p(unsafe_dir)
      unsafe = InstallShieldFixtureBuilder.build(
        unsafe_dir,
        version: 5,
        directories: [""],
        files: [{ name: "..\\evil.txt", data: "evil", compression: :stored }],
      )

      expect { cli.extract(unsafe, File.join(dir, "unsafe-out")) }
        .to raise_error(Omnizip::Formats::Error, /Failed to extract 1 of 1 file/)
    end
  end

  describe "#create" do
    it "is not supported" do
      output = File.join(dir, "out.hdr")

      expect { cli.run_dispatcher(:create, output, [], format: "installshield") }
        .to raise_error(Omnizip::Formats::UnsupportedFormatError, /not supported/)
    end
  end
end
