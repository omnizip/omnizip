# frozen_string_literal: true

require "spec_helper"
require "rbconfig"

# The protective ceiling a decoder may honor. No ceiling is configured by
# default: a stream's declaration is honored up to the format maximum.
RSpec.describe Omnizip::DictionarySizeLimit do
  around do |example|
    previous = ENV.fetch(described_class::ENV_VARIABLE, nil)
    example.run
  ensure
    if previous
      ENV[described_class::ENV_VARIABLE] = previous
    else
      ENV.delete(described_class::ENV_VARIABLE)
    end
  end

  let(:env_variable) { described_class::ENV_VARIABLE }

  describe "autoload placement" do
    # autoload? returns nil once the constant is loaded, so this has to
    # inspect a fresh process the way clean_load_spec does.
    it "is declared in the Omnizip namespace entry point" do
      lib = File.expand_path("../../lib", __dir__)
      script = 'require "omnizip"; print Omnizip.autoload?(:DictionarySizeLimit)'
      output = IO.popen([RbConfig.ruby, "-I", lib, "-e", script], &:read)

      expect(output).to eq("omnizip/dictionary_size_limit")
    end
  end

  describe ".validate!" do
    it "returns the declared size when it is within every limit" do
      expect(described_class.validate!(4096, format: "test", maximum: 1 << 20))
        .to eq(4096)
    end

    it "rejects a declaration above the format maximum" do
      expect do
        described_class.validate!(1 << 21, format: "test", maximum: 1 << 20)
      end.to raise_error(Omnizip::DecompressionError, /above the format maximum/)
    end

    it "rejects a declaration above the configured ceiling" do
      ENV[env_variable] = (1 << 10).to_s

      expect do
        described_class.validate!(1 << 20, format: "test", maximum: 1 << 24)
      end.to raise_error(Omnizip::DecompressionError, /above the configured limit/)
    end

    it "names the declared size, the ceiling, and the environment variable" do
      ENV[env_variable] = (1 << 20).to_s

      expect do
        described_class.validate!(256 * 1024 * 1024, format: "test", maximum: 1 << 30)
      end.to raise_error(
        Omnizip::DecompressionError,
        /268435456 bytes.*1048576 bytes.*OMNIZIP_MAX_DICT_SIZE=1048576/,
      )
    end

    it "accepts a declaration exactly at the ceiling" do
      ENV[env_variable] = (1 << 20).to_s

      expect(described_class.validate!(1 << 20, format: "test", maximum: 1 << 24))
        .to eq(1 << 20)
    end

    it "reads the environment on every call instead of caching a ceiling" do
      ENV[env_variable] = (1 << 10).to_s
      expect do
        described_class.validate!(1 << 11, format: "test", maximum: 1 << 20)
      end.to raise_error(Omnizip::DecompressionError)

      ENV[env_variable] = (1 << 12).to_s
      expect(described_class.validate!(1 << 11, format: "test", maximum: 1 << 20))
        .to eq(1 << 11)
    end

    it "treats an empty value as no ceiling" do
      ENV[env_variable] = ""

      expect(described_class.validate!(1 << 24, format: "test", maximum: 1 << 26))
        .to eq(1 << 24)
    end
  end

  describe ".configured_cap" do
    it "returns nil when the variable is unset" do
      ENV.delete(env_variable)

      expect(described_class.configured_cap).to be_nil
    end

    it "returns the parsed byte count" do
      ENV[env_variable] = "12345"

      expect(described_class.configured_cap).to eq(12_345)
    end

    it "fails loudly on a non-numeric value" do
      ENV[env_variable] = "not-a-size"

      expect { described_class.configured_cap }
        .to raise_error(ArgumentError, /must be a positive byte count.*"not-a-size"/)
    end

    it "fails loudly on a non-positive byte count" do
      ENV[env_variable] = "0"

      expect { described_class.configured_cap }
        .to raise_error(ArgumentError, /must be a positive byte count.*"0"/)
    end

    it "fails loudly on a negative byte count" do
      ENV[env_variable] = "-1024"

      expect { described_class.configured_cap }
        .to raise_error(ArgumentError, /must be a positive byte count.*"-1024"/)
    end
  end
end
