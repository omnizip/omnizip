# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Algorithms::PPMd7::ContextTree do
  let(:constants) { Omnizip::Algorithms::PPMd7::Constants }

  it "allocates nodes sequentially behind NULL and ROOT" do
    tree = described_class.new(4, 64)
    expect(tree.utilisation).to eq(2.0 / 64)
    expect(tree.node(described_class::NULL).suffix).to eq(described_class::NULL)
    expect(tree.node(described_class::ROOT).total).to eq(0)
  end

  it "walks the deepest existing path, most recent byte first" do
    tree = described_class.new(4, 64)
    expect(tree.walk([65, 66])).to eq([described_class::ROOT, 0])

    root = tree.node(described_class::ROOT)
    root.total = constants::CREATE_MIN_PARENT_OBS + 1
    tree.add_to_all_suffixes([65], 66, 0)
    child = root.child(65)
    expect(child).not_to eq(described_class::NULL)
    expect(tree.node(child).suffix).to eq(described_class::ROOT)
    expect(tree.walk([65])).to eq([child, 1])
    expect(tree.walk([65, 66])).to eq([child, 1])
  end

  it "creates a child only once the parent has been observed enough" do
    tree = described_class.new(4, 64)
    root = tree.node(described_class::ROOT)

    # A fresh root has total 0: the first observations only reach the
    # root, never a child.
    3.times { tree.add_to_all_suffixes([65], 66, 0) }
    expect(root.child(65)).to eq(described_class::NULL)
    expect(root.total).to eq(3)

    # total 3 is still <= CREATE_MIN_PARENT_OBS (4): no child yet.
    tree.add_to_all_suffixes([65], 66, 0)
    expect(root.child(65)).to eq(described_class::NULL)

    # total 4 > CREATE_MIN_PARENT_OBS is false too (4 <= 4); total 5
    # creates the child.
    tree.add_to_all_suffixes([65], 66, 0)
    expect(root.child(65)).not_to eq(described_class::NULL)
  end

  it "records the symbol at the root and at every reached context" do
    tree = described_class.new(4, 1 << 10)
    text = "abcabcabcabcd"
    text.each_byte.with_index do |byte, index|
      history = text.byteslice(0, index).bytes.last(4).reverse
      tree.add_to_all_suffixes(history, byte, index)
    end
    root = tree.node(described_class::ROOT)
    expect(root.find_symbol(97)).to eq([0, 4])
    expect(root.find_symbol(100)).to eq([3, 1])
    expect(root.total).to eq(text.bytesize)
    deep = tree.walk("cba".bytes)[0]
    expect(deep).not_to eq(described_class::ROOT)
    expect(tree.node(deep).find_symbol(100)).not_to be_nil
  end

  it "stops learning when the arena is full" do
    tree = described_class.new(4, 3) # NULL, ROOT and one more node only
    root = tree.node(described_class::ROOT)
    10.times { tree.add_to_all_suffixes([65, 66], 67, 0) }
    expect(tree.utilisation).to eq(1.0)
    expect(root.total).to eq(10)
    # The one free node was taken by the first child; the deeper
    # context never got one, and nothing grew past the arena.
    expect(tree.node(root.child(65)).child(66)).to eq(described_class::NULL)
  end

  it "resets to a fresh arena" do
    tree = described_class.new(4, 64)
    10.times { |i| tree.add_to_all_suffixes([65], 66, i) }
    tree.reset
    expect(tree.utilisation).to eq(2.0 / 64)
    expect(tree.node(described_class::ROOT).total).to eq(0)
    expect(tree.node(described_class::ROOT).child(65)).to eq(described_class::NULL)
  end
end
