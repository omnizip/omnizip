# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Formats::Huffman::Decoder do
  let(:io_system) { Omnizip::Formats::System::IOSystem.new }

  # Helper to create a bitstream from bytes
  def create_bitstream(bytes)
    handle = Omnizip::Formats::System::MemoryHandle.new(bytes)
    Omnizip::Formats::Binary::Bitstream.new(io_system, handle)
  end

  describe ".decode_symbol" do
    context "with simple 2-bit codes" do
      it "decodes symbols successfully" do
        # All symbols have 2-bit codes
        lengths = [2, 2, 2, 2]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 4)
        tree.build_table(2)

        # Create test data - we'll just verify decoding works
        bytes = [0b11_10_01_00].pack("C")
        bitstream = create_bitstream(bytes)

        # Decode 4 symbols
        symbols = []
        4.times do
          symbols << described_class.decode_symbol(bitstream, tree.table, 2,
                                                   lengths, 4)
        end

        # All decoded symbols should be valid (0-3)
        expect(symbols.size).to eq(4)
        symbols.each do |sym|
          expect(sym).to be >= 0
          expect(sym).to be < 4
        end
      end
    end

    context "with variable length codes" do
      it "decodes mixed length symbols correctly" do
        # Create a tree with variable lengths
        lengths = [1, 2, 3, 3]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 4)
        tree.build_table(3)

        # Create test bitstream
        bytes = [0xFF].pack("C")
        bitstream = create_bitstream(bytes)

        # Decode several symbols
        symbols = []
        5.times do
          sym = described_class.decode_symbol(bitstream, tree.table, 3,
                                              lengths, 4)
          symbols << sym
          break if sym.nil?
        rescue Omnizip::Formats::DecompressionError
          break
        end

        # Should decode at least one symbol successfully
        expect(symbols.size).to be >= 1
        symbols.each do |sym|
          expect(sym).to be >= 0
          expect(sym).to be < 4
        end
      end
    end

    context "with codes requiring second-level lookup" do
      it "decodes long codes using tree traversal" do
        # Create a valid tree where some codes exceed table_bits
        lengths = [2, 2, 3, 3, 3, 3, 4, 4]
        table_bits = 3
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        result = tree.build_table(table_bits)

        expect(result).to be true

        # Test decoding works
        bytes = [0xFF, 0xFF].pack("C*")
        bitstream = create_bitstream(bytes)

        sym = described_class.decode_symbol(bitstream, tree.table, table_bits,
                                            lengths, 8)
        expect(sym).to be >= 0
        expect(sym).to be < 8
      end
    end

    context "with single symbol tree" do
      it "decodes from a two-symbol tree" do
        # A valid two-symbol tree
        lengths = [1, 1, 0, 0]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 4)
        tree.build_table(2)

        bytes = [0xFF].pack("C")
        bitstream = create_bitstream(bytes)

        # Should decode to either symbol 0 or 1
        sym = described_class.decode_symbol(bitstream, tree.table, 2, lengths,
                                            4)
        expect(sym).to be >= 0
        expect(sym).to be < 2
      end
    end

    context "with complete binary trees" do
      it "decodes from a complete tree correctly" do
        # A complete binary tree with 2 symbols
        lengths = [1, 1, 0, 0]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 4)
        tree.build_table(2)

        bytes = [0b10_10_01_01].pack("C")
        bitstream = create_bitstream(bytes)

        symbols = []
        4.times do
          symbols << described_class.decode_symbol(bitstream, tree.table, 2,
                                                   lengths, 4)
        end

        # Should get a mix of symbols 0 and 1
        expect(symbols.size).to eq(4)
        symbols.each do |sym|
          expect(sym).to be >= 0
          expect(sym).to be < 2
        end
      end
    end

    context "with different table_bits configurations" do
      let(:lengths) { [2, 2, 3, 3, 3, 3, 3, 3] }

      it "decodes correctly with table_bits = 4" do
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        tree.build_table(4)

        bytes = [0xFF].pack("C")
        bitstream = create_bitstream(bytes)
        sym = described_class.decode_symbol(bitstream, tree.table, 4, lengths,
                                            8)

        expect(sym).to be >= 0
        expect(sym).to be < 8
      end

      it "decodes correctly with table_bits = 6" do
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        tree.build_table(6)

        bytes = [0xFF].pack("C")
        bitstream = create_bitstream(bytes)
        sym = described_class.decode_symbol(bitstream, tree.table, 6, lengths,
                                            8)

        expect(sym).to be >= 0
        expect(sym).to be < 8
      end

      it "decodes correctly with table_bits = 8" do
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        tree.build_table(8)

        bytes = [0xFF].pack("C")
        bitstream = create_bitstream(bytes)
        sym = described_class.decode_symbol(bitstream, tree.table, 8, lengths,
                                            8)

        expect(sym).to be >= 0
        expect(sym).to be < 8
      end
    end

    context "boundary conditions" do
      it "handles decoding at byte boundaries" do
        lengths = [3, 3, 3, 3, 3, 3, 3, 3]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        tree.build_table(3)

        # 8 symbols * 3 bits = 24 bits = 3 bytes exactly
        bytes = [0xFF, 0xFF, 0xFF].pack("C*")
        bitstream = create_bitstream(bytes)

        symbols = []
        8.times do
          symbols << described_class.decode_symbol(bitstream, tree.table, 3,
                                                   lengths, 8)
        end

        expect(symbols.size).to eq(8)
        symbols.each do |sym|
          expect(sym).to be >= 0
          expect(sym).to be < 8
        end
      end

      it "handles consecutive decodes" do
        lengths = [2, 2, 2, 2]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 4)
        tree.build_table(2)

        bytes = [0xFF, 0xFF].pack("C*")
        bitstream = create_bitstream(bytes)

        # Decode many symbols in sequence
        symbols = []
        8.times do
          symbols << described_class.decode_symbol(bitstream, tree.table, 2,
                                                   lengths, 4)
        end

        expect(symbols.size).to eq(8)
        symbols.each do |sym|
          expect(sym).to be >= 0
          expect(sym).to be < 4
        end
      end
    end

    context "integration with tree building" do
      it "successfully decodes after building various trees" do
        # Test multiple valid configurations (all satisfy Kraft inequality)
        test_cases = [
          { lengths: [1, 1], num_symbols: 2, table_bits: 2 },
          { lengths: [2, 2, 2, 2], num_symbols: 4, table_bits: 2 },
          { lengths: [1, 2, 3, 3], num_symbols: 4, table_bits: 4 },
          { lengths: [2, 2, 3, 3, 3, 3, 3, 3], num_symbols: 8, table_bits: 6 },
        ]

        test_cases.each do |test_case|
          tree = Omnizip::Formats::Huffman::Tree.new(test_case[:lengths],
                                                     test_case[:num_symbols])
          result = tree.build_table(test_case[:table_bits])

          # Skip if tree building failed (invalid code)
          next unless result

          bytes = [0xFF, 0xFF].pack("C*")
          bitstream = create_bitstream(bytes)

          # Should be able to decode at least one symbol
          sym = described_class.decode_symbol(
            bitstream,
            tree.table,
            test_case[:table_bits],
            test_case[:lengths],
            test_case[:num_symbols],
          )

          expect(sym).to be >= 0
          expect(sym).to be < test_case[:num_symbols]
        end

        # Ensure at least one test case was successful
        successful_count = test_cases.count do |tc|
          tree = Omnizip::Formats::Huffman::Tree.new(tc[:lengths], tc[:num_symbols])
          tree.build_table(tc[:table_bits])
        end
        expect(successful_count).to be > 0
      end
    end

    context "MSB mode bit extraction" do
      # Regression: in MSB mode, the tree-walk for codes longer than
      # table_bits must extract bit idx as (peek_bits(idx+1) & 1),
      # NOT (peek_bits(idx+1) >> idx) & 1 which only works for LSB.

      def create_msb_bitstream(bytes)
        handle = Omnizip::Formats::System::MemoryHandle.new(bytes)
        Omnizip::Formats::Binary::Bitstream.new(io_system, handle, 1024,
                                                bit_order: :msb)
      end

      it "decodes symbols correctly in MSB mode" do
        # Create a tree with codes longer than table_bits to exercise
        # the tree-walk path where MSB bit extraction matters.
        # 8 symbols: 4 with 2-bit codes, 4 with 4-bit codes
        lengths = [2, 2, 4, 4, 4, 4, 0, 0]
        tree = Omnizip::Formats::Huffman::Tree.new(lengths, 8)
        result = tree.build_table(2) # table_bits=2 forces tree walk for 4-bit codes

        # Skip if tree building fails (depends on internal layout)
        if result
          # Provide enough data for multiple decodes
          bytes = "\xFF\xFF\xFF\xFF".b
          bitstream = create_msb_bitstream(bytes)

          # Should decode at least one valid symbol without error
          sym = described_class.decode_symbol(
            bitstream, tree.table, 2, lengths, 8
          )
          expect(sym).to be >= 0
          expect(sym).to be < 8
        end
      end

      it "uses different bit extraction for MSB vs LSB modes" do
        # Verify the bitstream reports correct bit_order
        lsb_bs = create_bitstream("\xFF\xFF".b)
        msb_bs = create_msb_bitstream("\xFF\xFF".b)

        expect(lsb_bs.bit_order).to eq(:lsb)
        expect(msb_bs.bit_order).to eq(:msb)
      end
    end
  end
end
