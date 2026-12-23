# frozen_string_literal: true

require "spec_helper"

RSpec.describe Omnizip::Context do
  subject(:context) { described_class.new }

  describe ".current" do
    it "is the Context returned by Omnizip.context" do
      expect(Omnizip.context).to be_a(described_class)
      expect(described_class.current).to equal(Omnizip.context)
    end

    it "is shared by all threads of the Ractor" do
      expect(Thread.new { Omnizip.context }.value).to equal(Omnizip.context)
    end

    it "is not Ractor-shareable" do
      skip "Ractor is not available on #{RUBY_ENGINE}" unless defined?(Ractor)

      expect(Ractor.shareable?(Omnizip.context)).to be(false)
    end
  end

  describe ".main?" do
    it "is true on the main Ractor" do
      expect(described_class.main?).to be(true)
    end
  end

  describe "#memo" do
    it "computes a value once per owner and key" do
      calls = 0
      first = context.memo(:owner, :value) do
        calls += 1
        :computed
      end
      second = context.memo(:owner, :value) { :other }

      expect([first, second, calls]).to eq([:computed, :computed, 1])
    end

    it "treats a cached nil as present" do
      context.memo(:owner, :nil_value) { nil }

      expect(context.memo(:owner, :nil_value) { :other }).to be_nil
    end

    it "keys state by owner" do
      context.write(:first_owner, :key, 1)
      context.write(:second_owner, :key, 2)

      expect([context.read(:first_owner, :key),
              context.read(:second_owner, :key)]).to eq([1, 2])
    end
  end

  describe "#read, #write, #delete and #key?" do
    it "manages per-owner values" do
      expect(context.key?(:owner, :key)).to be(false)
      expect(context.read(:owner, :key)).to be_nil

      expect(context.write(:owner, :key, 42)).to eq(42)
      expect(context.key?(:owner, :key)).to be(true)
      expect(context.read(:owner, :key)).to eq(42)

      expect(context.delete(:owner, :key)).to eq(42)
      expect(context.key?(:owner, :key)).to be(false)
      expect(context.delete(:owner, :key)).to be_nil
    end
  end

  describe "#clear!" do
    it "drops every piece of context state" do
      context.write(:owner, :key, 42)

      expect(context.clear!).to equal(context)
      expect(context.read(:owner, :key)).to be_nil
      expect(context.key?(:owner, :key)).to be(false)
    end
  end

  describe "architecture" do
    let(:lib_root) { File.expand_path("../../lib", __dir__) }
    let(:header) { "#{File.dirname(lib_root)}/" }

    it "keeps Ractor-local storage inside Context" do
      own_file = File.join(lib_root, "omnizip", "context.rb")
      offenders = Dir.glob(File.join(lib_root, "**", "*.rb")).filter_map do |path|
        next if path == own_file
        next unless File.read(path).match?(/\bRactor(?:\.current)?\s*\[/)

        path.delete_prefix(header)
      end

      expect(offenders).to be_empty
    end

    it "has no legacy RactorState references" do
      offenders = Dir.glob(File.join(lib_root, "**", "*.rb")).filter_map do |path|
        next unless File.read(path).match?(/\bRactorState\b/)

        path.delete_prefix(header)
      end

      expect(offenders).to be_empty
    end
  end
end
