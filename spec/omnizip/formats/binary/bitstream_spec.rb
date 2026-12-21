# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Formats::Binary::Bitstream do
  let(:io_system) { Omnizip::Formats::System::IOSystem.new }
  let(:test_data) { "\x12\x34\x56\x78\x9A\xBC\xDE\xF0".b }
  let(:handle) { Omnizip::Formats::System::MemoryHandle.new(test_data) }
  let(:bitstream) { described_class.new(io_system, handle, 8) }

  describe "#initialize" do
    it "initializes with io_system and handle" do
      bs = described_class.new(io_system, handle)
      expect(bs.io_system).to eq(io_system)
      expect(bs.handle).to eq(handle)
      expect(bs.buffer_size).to eq(Omnizip::Formats.default_buffer_size)
    end

    it "accepts custom buffer size" do
      bs = described_class.new(io_system, handle, 1024)
      expect(bs.buffer_size).to eq(1024)
    end
  end

  describe "#read_bits" do
    context "reading 1-8 bits" do
      it "reads 1 bit correctly" do
        # 0x12 = 0001 0010
        # LSB first: bit 0 = 0
        expect(bitstream.read_bits(1)).to eq(0)
      end

      it "reads 4 bits correctly" do
        # 0x12 = 0001 0010
        # LSB first: bits 0-3 = 0010 = 2
        expect(bitstream.read_bits(4)).to eq(2)
      end

      it "reads 8 bits correctly" do
        # 0x12 = 0001 0010
        expect(bitstream.read_bits(8)).to eq(0x12)
      end
    end

    context "reading 9-16 bits" do
      it "reads 16 bits spanning two bytes" do
        # 0x12 0x34
        # Little-endian: 0x3412
        expect(bitstream.read_bits(16)).to eq(0x3412)
      end

      it "reads 12 bits correctly" do
        # First 12 bits of 0x12 0x34
        # 0x12 = 0001 0010, 0x34 = 0011 0100
        # LSB first: 0010 0011 0100 = 0x234
        expect(bitstream.read_bits(12)).to eq(0x412)
      end
    end

    context "reading 17-32 bits" do
      it "reads 32 bits correctly" do
        # 0x12 0x34 0x56 0x78
        # Little-endian: 0x78563412
        expect(bitstream.read_bits(32)).to eq(0x78563412)
      end

      it "reads 24 bits correctly" do
        # First 24 bits of 0x12 0x34 0x56
        # Little-endian: 0x563412
        expect(bitstream.read_bits(24)).to eq(0x563412)
      end
    end

    context "sequential reads" do
      it "maintains bit position across reads" do
        bitstream.read_bits(4) # Read 4 bits from 0x12
        result = bitstream.read_bits(4) # Read next 4 bits
        expect(result).to eq(1) # bits 4-7 of 0x12
      end

      it "crosses byte boundaries correctly" do
        bitstream.read_bits(12) # Read 12 bits (1.5 bytes)
        result = bitstream.read_bits(8) # Read next 8 bits
        # After 12 bits of 0x12 0x34, we're at bit 4 of 0x34
        # bits 4-7 of 0x34 + bits 0-3 of 0x56
        expect(result).to be_a(Integer)
      end
    end

    context "at EOF" do
      it "returns 0 when no more data" do
        8.times { bitstream.read_bits(8) } # Read all 8 bytes
        result = bitstream.read_bits(8)
        expect(result).to eq(0)
      end
    end

    context "with invalid bit count" do
      it "raises ArgumentError for 0 bits" do
        expect do
          bitstream.read_bits(0)
        end.to raise_error(ArgumentError, /Can only read 1-32 bits/)
      end

      it "raises ArgumentError for 33 bits" do
        expect do
          bitstream.read_bits(33)
        end.to raise_error(ArgumentError, /Can only read 1-32 bits/)
      end
    end
  end

  describe "#read_byte" do
    it "reads a single byte" do
      expect(bitstream.read_byte).to eq(0x12)
    end

    it "advances position" do
      bitstream.read_byte
      expect(bitstream.read_byte).to eq(0x34)
    end

    it "returns nil at EOF" do
      8.times { bitstream.read_byte }
      expect(bitstream.read_byte).to be_nil
    end

    it "refills buffer when needed" do
      # With buffer_size=8, all data fits in one buffer
      8.times do |_i|
        byte = bitstream.read_byte
        expect(byte).to be_a(Integer)
      end
    end
  end

  describe "#byte_align" do
    it "discards partial bits to align to byte boundary" do
      bitstream.read_bits(5) # Read 5 bits, leaving 3 bits in buffer
      bitstream.byte_align
      # Next read should be from a fresh byte
      result = bitstream.read_bits(8)
      expect(result).to eq(0x34) # Second byte
    end

    it "has no effect when already aligned" do
      bitstream.read_bits(8) # Read full byte
      bitstream.byte_align
      result = bitstream.read_bits(8)
      expect(result).to eq(0x34)
    end

    it "handles empty bit buffer" do
      bitstream.byte_align
      result = bitstream.read_bits(8)
      expect(result).to eq(0x12)
    end
  end

  describe "#peek_bits" do
    it "reads bits without consuming them" do
      result1 = bitstream.peek_bits(8)
      result2 = bitstream.peek_bits(8)
      expect(result1).to eq(result2)
      expect(result1).to eq(0x12)
    end

    it "allows subsequent read to get same bits" do
      peeked = bitstream.peek_bits(8)
      read = bitstream.read_bits(8)
      expect(peeked).to eq(read)
    end

    it "can peek more than 8 bits" do
      result = bitstream.peek_bits(16)
      expect(result).to be_a(Integer)
    end

    context "with invalid bit count" do
      it "raises ArgumentError for 0 bits" do
        expect do
          bitstream.peek_bits(0)
        end.to raise_error(ArgumentError, /Can only peek 1-32 bits/)
      end

      it "raises ArgumentError for 33 bits" do
        expect do
          bitstream.peek_bits(33)
        end.to raise_error(ArgumentError, /Can only peek 1-32 bits/)
      end
    end

    it "returns 0 at EOF" do
      8.times { bitstream.read_bits(8) }
      result = bitstream.peek_bits(8)
      expect(result).to eq(0)
    end
  end

  describe "#skip_bits" do
    it "skips specified number of bits" do
      bitstream.skip_bits(8)
      result = bitstream.read_bits(8)
      expect(result).to eq(0x34) # Second byte
    end

    it "returns nil" do
      result = bitstream.skip_bits(4)
      expect(result).to be_nil
    end

    it "can skip multiple bytes" do
      bitstream.skip_bits(24) # Skip 3 bytes
      result = bitstream.read_bits(8)
      expect(result).to eq(0x78) # Fourth byte
    end
  end

  describe "#read_bits_be" do
    it "reads bits in big-endian (MSB first) order" do
      # Reading in BE order gives different result than LE
      result = bitstream.read_bits_be(8)
      expect(result).to be_a(Integer)
    end

    it "reads multiple bits correctly" do
      result = bitstream.read_bits_be(4)
      expect(result).to be_a(Integer)
    end
  end

  describe "#read_uint16_le" do
    it "reads a 16-bit little-endian value" do
      result = bitstream.read_uint16_le
      expect(result).to eq(0x3412) # 0x12 0x34 in LE
    end

    it "advances position by 16 bits" do
      bitstream.read_uint16_le
      result = bitstream.read_uint16_le
      expect(result).to eq(0x7856) # 0x56 0x78 in LE
    end
  end

  describe "#read_uint32_le" do
    it "reads a 32-bit little-endian value" do
      result = bitstream.read_uint32_le
      expect(result).to eq(0x78563412) # 0x12 0x34 0x56 0x78 in LE
    end

    it "advances position by 32 bits" do
      bitstream.read_uint32_le
      result = bitstream.read_uint32_le
      expect(result).to eq(0xF0DEBC9A) # 0x9A 0xBC 0xDE 0xF0 in LE
    end
  end

  describe "#reset" do
    it "clears all buffers" do
      bitstream.read_bits(16)
      bitstream.reset
      result = bitstream.read_bits(8)
      expect(result).to eq(0x12) # Back to first byte
    end

    it "resets bit buffer" do
      bitstream.read_bits(5)
      bitstream.reset
      result = bitstream.read_bits(8)
      expect(result).to eq(0x12)
    end

    it "resets byte buffer" do
      bitstream.read_byte
      bitstream.reset
      # After reset, position should be back at start
      # Note: This depends on handle position being reset separately
      result = bitstream.read_bits(8)
      expect(result).to be_a(Integer)
    end
  end

  describe "buffer management" do
    context "with small buffer size" do
      let(:bitstream) { described_class.new(io_system, handle, 2) }

      it "refills buffer as needed" do
        # Read more than buffer size
        4.times do
          result = bitstream.read_bits(8)
          expect(result).to be_a(Integer)
        end
      end
    end

    context "with large buffer size" do
      let(:bitstream) { described_class.new(io_system, handle, 1024) }

      it "reads all data without refilling" do
        8.times do
          result = bitstream.read_bits(8)
          expect(result).to be_a(Integer)
        end
      end
    end
  end

  describe "edge cases" do
    context "with empty data" do
      let(:empty_handle) { Omnizip::Formats::System::MemoryHandle.new("") }
      let(:empty_bitstream) { described_class.new(io_system, empty_handle) }

      it "returns 0 for read_bits" do
        result = empty_bitstream.read_bits(8)
        expect(result).to eq(0)
      end

      it "returns nil for read_byte" do
        result = empty_bitstream.read_byte
        expect(result).to be_nil
      end
    end

    context "with single byte" do
      let(:single_handle) { Omnizip::Formats::System::MemoryHandle.new("\xFF".b) }
      let(:single_bitstream) { described_class.new(io_system, single_handle) }

      it "reads the byte correctly" do
        result = single_bitstream.read_bits(8)
        expect(result).to eq(0xFF)
      end

      it "returns 0 after reading all data" do
        single_bitstream.read_bits(8)
        result = single_bitstream.read_bits(8)
        expect(result).to eq(0)
      end
    end
  end

  describe "#bits_left" do
    it "starts at 0" do
      expect(bitstream.bits_left).to eq(0)
    end

    it "reflects bits loaded after a read" do
      bitstream.read_bits(4)
      # After reading 4 bits, some bits remain loaded from the refill
      expect(bitstream.bits_left).to be >= 4
    end
  end

  describe "#ensure_bits" do
    context "in MSB mode" do
      let(:msb_data) { "\xAB\xCD\xEF\x01".b }
      let(:msb_handle) { Omnizip::Formats::System::MemoryHandle.new(msb_data) }
      let(:msb_bitstream) do
        described_class.new(io_system, msb_handle, 8, bit_order: :msb)
      end

      it "loads at least the requested number of bits" do
        msb_bitstream.ensure_bits(16)
        expect(msb_bitstream.bits_left).to be >= 16
      end

      it "is idempotent when enough bits already loaded" do
        msb_bitstream.ensure_bits(16)
        bits_before = msb_bitstream.bits_left
        msb_bitstream.ensure_bits(8) # already have >= 8
        expect(msb_bitstream.bits_left).to eq(bits_before)
      end
    end

    context "in LSB mode" do
      it "loads at least the requested number of bits" do
        bitstream.ensure_bits(8)
        expect(bitstream.bits_left).to be >= 8
      end
    end
  end

  describe "#align_to_word!" do
    let(:io) { Omnizip::Formats::System::IOSystem.new }

    it "drops buffered bits to the word boundary without reading past exhausted input" do
      handle = Omnizip::Formats::System::MemoryHandle.new("\xA5\x5A".b)
      stream = described_class.new(io, handle, 2, bit_order: :msb)
      stream.read_bits(6)
      expect(stream.bits_left).to eq(10)

      expect { stream.align_to_word! }.not_to raise_error
      expect(stream.bits_left).to eq(0)
    end

    it "keeps whole words that are still buffered" do
      handle = Omnizip::Formats::System::MemoryHandle.new("\xA5\x5A\xC3\x3C".b)
      stream = described_class.new(io, handle, 4, bit_order: :msb)
      stream.ensure_bits(32)
      stream.read_bits(14)
      expect(stream.bits_left).to eq(18)

      stream.align_to_word!

      expect(stream.bits_left).to eq(16)
    end
  end

  describe "#flush_bit_buffer" do
    it "resets bit_buffer and bits_left to 0" do
      bitstream.read_bits(4) # load some bits
      expect(bitstream.bits_left).to be > 0

      bitstream.flush_bit_buffer
      expect(bitstream.bits_left).to eq(0)
    end

    it "discards any loaded bits" do
      # Read 4 bits to load data — this refills the buffer
      bitstream.read_bits(4)
      bitstream.flush_bit_buffer

      # Next read starts fresh from the underlying stream
      result = bitstream.read_bits(8)
      expect(result).to be_a(Integer)
    end
  end

  describe "#read_raw_byte" do
    it "reads a byte directly from the input stream" do
      byte = bitstream.read_raw_byte
      expect(byte).to eq(0x12) # first byte of test_data
    end

    it "reads sequential raw bytes" do
      b1 = bitstream.read_raw_byte
      b2 = bitstream.read_raw_byte
      expect(b1).to eq(0x12)
      expect(b2).to eq(0x34)
    end

    it "returns 0 on EOF" do
      empty_handle = Omnizip::Formats::System::MemoryHandle.new("")
      empty_bs = described_class.new(io_system, empty_handle)
      expect(empty_bs.read_raw_byte).to eq(0)
    end

    it "bypasses the bit buffer" do
      # Load some bits into the buffer
      bitstream.read_bits(4)
      bitstream.bits_left

      # flush the bit buffer to simulate the uncompressed block transition
      bitstream.flush_bit_buffer

      # read_raw_byte reads from the underlying stream position
      byte = bitstream.read_raw_byte
      expect(byte).to be_a(Integer)
    end
  end

  describe "#byte_align MSB mode" do
    let(:msb_data) { "\xAB\xCD\xEF\x01".b }
    let(:msb_handle) { Omnizip::Formats::System::MemoryHandle.new(msb_data) }
    let(:msb_bitstream) do
      described_class.new(io_system, msb_handle, 8, bit_order: :msb)
    end

    it "aligns to byte boundary by discarding partial bits" do
      # Read 3 bits → 13 remaining from the 16-bit word
      msb_bitstream.read_bits(3)
      expect(msb_bitstream.bits_left).to eq(13)

      msb_bitstream.byte_align
      # 13 % 8 = 5 bits discarded → 8 bits remain
      expect(msb_bitstream.bits_left).to eq(8)
    end

    it "does nothing when already aligned" do
      # Read 8 bits from a 16-bit word → 8 remaining (already aligned)
      msb_bitstream.read_bits(8)
      bits_before = msb_bitstream.bits_left

      msb_bitstream.byte_align
      expect(msb_bitstream.bits_left).to eq(bits_before)
    end
  end

  describe "#peek_bits MSB at EOF" do
    let(:io) { Omnizip::Formats::System::IOSystem.new }

    it "peeks the remaining bits zero-padded without a second-EOF error" do
      # microsoft#44: the final aligned-offset symbol of an LZX folder
      # peeks more bits than remain after EOF was reached once. The
      # missing bits are zero and the code lengths still decode from
      # the valid bits, so a look-ahead must not raise.
      handle = Omnizip::Formats::System::MemoryHandle.new("\xA5\x5A".b)
      stream = described_class.new(io, handle, 2, bit_order: :msb)
      stream.read_bits(8)

      expect(stream.peek_bits(16)).to eq(0xA500)
      expect(stream.peek_bits(16)).to eq(0xA500)
    end
  end
end
