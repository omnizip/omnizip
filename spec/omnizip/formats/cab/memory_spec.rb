# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"

RSpec.describe "Omnizip::Formats Memory Management" do
  let(:fixtures_dir) { File.expand_path("../fixtures/libmspack/cabd", __dir__) }

  # Helper to get memory usage in KB
  def memory_usage_kb
    `ps -o rss= -p #{Process.pid}`.strip.to_i
  end

  # Helper to count open file descriptors
  def open_fd_count
    if RUBY_PLATFORM.include?("darwin")
      `lsof -p #{Process.pid} 2>/dev/null | wc -l`.strip.to_i
    else
      Dir["/proc/self/fd/*"].length
    end
  rescue StandardError
    0
  end

  describe "CAB::Extractor" do
    let(:decompressor) { Omnizip::Formats::CAB::Decompressor.new }
    let(:cab_file) { File.join(fixtures_dir, "normal_2files_1folder.cab") }

    describe "#extract_all" do
      it "cleans up resources after extraction" do
        fds_before = open_fd_count

        5.times do
          Dir.mktmpdir do |tmpdir|
            cabinet = decompressor.open(cab_file)
            extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                             decompressor)
            extractor.extract_all(cabinet, tmpdir)
          end
        end

        fds_after = open_fd_count

        # Allow some variance but should not grow significantly
        expect(fds_after).to be <= fds_before + 5
      end

      it "cleans up resources even when extraction fails" do
        fds_before = open_fd_count

        5.times do
          Dir.mktmpdir do |tmpdir|
            cabinet = decompressor.open(cab_file)
            extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                             decompressor)

            # Simulate extraction that might fail
            begin
              extractor.extract_all(cabinet, tmpdir)
            rescue StandardError
              # Ignore errors
            end
          end
        end

        fds_after = open_fd_count
        expect(fds_after).to be <= fds_before + 5
      end
    end

    describe "#reset_state" do
      it "clears all internal state" do
        cabinet = decompressor.open(cab_file)
        extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                         decompressor)

        # Perform extraction to populate state
        Dir.mktmpdir do |tmpdir|
          extractor.extract_all(cabinet, tmpdir)
        end

        # reset_state is called automatically in ensure block
        expect(extractor).to be_idle
      end

      it "frees the decompressor it releases" do
        # This spec observes the Ruby decompressor factory's lifecycle —
        # mechanics the native engine tier replaces — so it runs against
        # the pure-Ruby path even when the extension is available.
        allow(Omnizip::Formats::Native).to receive(:available?).and_return(false)
        cabinet = decompressor.open(cab_file)
        extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                         decompressor)
        created = nil
        allow(decompressor).to(
          receive(:create_decompressor).and_wrap_original do |original, *args|
            created = original.call(*args)
          end,
        )

        Dir.mktmpdir do |tmpdir|
          extractor.extract_file(cabinet.files.first,
                                 File.join(tmpdir, "out.txt"))
        end

        expect(created).not_to be_nil
        expect(created).to receive(:free).and_call_original

        extractor.reset_state
      end

      it "clears internal state when the progress callback raises" do
        cabinet = decompressor.open(cab_file)
        extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                         decompressor)

        expect do
          Dir.mktmpdir do |tmpdir|
            extractor.extract_all(cabinet, tmpdir,
                                  progress: ->(*) { raise "progress boom" })
          end
        end.to raise_error(RuntimeError, "progress boom")

        expect(extractor).to be_idle
      end
    end
  end

  describe "CAB::Parser" do
    let(:decompressor) { Omnizip::Formats::CAB::Decompressor.new }
    let(:cab_file) { File.join(fixtures_dir, "normal_2files_1folder.cab") }
    let(:invalid_file) { File.join(fixtures_dir, "nonexistent.cab") }

    it "closes file handle after successful parse" do
      fds_before = open_fd_count

      5.times { decompressor.open(cab_file) }

      fds_after = open_fd_count
      expect(fds_after).to be <= fds_before + 2
    end

    it "closes file handle even when parse fails" do
      fds_before = open_fd_count

      5.times do
        decompressor.open(invalid_file)
      rescue Omnizip::Formats::IOError
        # Expected
      end

      fds_after = open_fd_count
      expect(fds_after).to be <= fds_before + 2
    end
  end

  describe "Decompressors" do
    describe "LZX" do
      let(:lzx_cab) { File.join(fixtures_dir, "lzx-premature-matches.cab") }

      it "releases extractor state after extraction" do
        skip "LZX fixture not available" unless File.exist?(lzx_cab)

        decompressor = Omnizip::Formats::CAB::Decompressor.new
        decompressor.salvage = true
        cabinet = decompressor.search(lzx_cab) || decompressor.open(lzx_cab)
        extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                         decompressor)
        created = []
        allow(decompressor).to(
          receive(:create_decompressor).and_wrap_original do |original, *args|
            original.call(*args).tap { |d| created << d }
          end,
        )

        Dir.mktmpdir do |tmpdir|
          extractor.extract_all(cabinet, tmpdir)
        rescue StandardError
          # Some test files may be intentionally malformed
        end

        # The rescue above swallows a malformed fixture, so assert the run
        # actually built state before claiming it was released.
        expect(created).not_to be_empty
        # After extraction, reset_state should have released all extraction state
        expect(extractor).to be_idle
      end
    end

    describe "MSZIP/LZX/Quantum" do
      let(:mixed_cab) { File.join(fixtures_dir, "mszip_lzx_qtm.cab") }

      it "releases extractor state after extraction" do
        skip "Mixed-format fixture not available" unless File.exist?(mixed_cab)

        decompressor = Omnizip::Formats::CAB::Decompressor.new
        decompressor.salvage = true
        cabinet = decompressor.search(mixed_cab) || decompressor.open(mixed_cab)
        extractor = Omnizip::Formats::CAB::Extractor.new(decompressor.io_system,
                                                         decompressor)
        created = []
        allow(decompressor).to(
          receive(:create_decompressor).and_wrap_original do |original, *args|
            original.call(*args).tap { |d| created << d }
          end,
        )

        Dir.mktmpdir do |tmpdir|
          extractor.extract_all(cabinet, tmpdir)
        rescue StandardError
          # Some test files may be intentionally malformed
        end

        expect(created).not_to be_empty
        expect(extractor).to be_idle
      end
    end
  end

  describe "Repeated extraction stress test" do
    let(:cab_files) do
      Dir.glob(File.join(fixtures_dir, "*.cab")).select do |f|
        # Skip multi-part and special files
        !f.include?("multi") && !f.include?("split")
      end.first(5) # Limit to 5 files for test speed
    end

    it "does not leak memory or file handles across multiple extractions" do
      skip "No CAB fixtures found" if cab_files.empty?

      mem_before = memory_usage_kb
      fds_before = open_fd_count

      # Run 3 iterations of extracting all files
      3.times do
        cab_files.each do |cab_file|
          next unless File.exist?(cab_file)

          Dir.mktmpdir do |tmpdir|
            decompressor = Omnizip::Formats::CAB::Decompressor.new
            decompressor.salvage = true # Don't fail on problematic files
            cabinet = decompressor.search(cab_file) || decompressor.open(cab_file)
            decompressor.extract_all(cabinet, tmpdir, salvage: true)
          rescue StandardError => e
            # Some test files may be intentionally malformed
            warn "Skipping #{File.basename(cab_file)}: #{e.message}"
          end

          # Force GC to ensure we're measuring actual leaks, not just pending GC
          GC.start
        end
      end

      mem_after = memory_usage_kb
      fds_after = open_fd_count

      # Memory should not grow by more than 10MB (10,240 KB)
      mem_growth = mem_after - mem_before
      expect(mem_growth).to be < 10_240,
                            "Memory grew by #{mem_growth} KB (#{mem_growth / 1024} MB)"

      # File descriptors should not leak
      fd_growth = fds_after - fds_before
      expect(fd_growth).to be < 10,
                           "File descriptors grew by #{fd_growth}"
    end
  end
end
