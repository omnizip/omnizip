# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe "CycloneDX SBOM" do
  sbom_path = File.expand_path("../../sbom/omnizip.cdx.json", __dir__)
  gemspec_path = File.expand_path("../../omnizip.gemspec", __dir__)

  let(:sbom) { JSON.parse(File.read(sbom_path)) }
  let(:components) { sbom.fetch("components") }

  it "is a CycloneDX 1.5 document with a uuid serial number" do
    expect(sbom["bomFormat"]).to eq("CycloneDX")
    expect(sbom["specVersion"]).to eq("1.5")
    expect(sbom["serialNumber"]).to match(/\Aurn:uuid:[0-9a-f-]{36}\z/)
  end

  it "describes the current gem version" do
    root = sbom.dig("metadata", "component")
    expect(root["name"]).to eq("omnizip")
    expect(root["version"]).to eq(Omnizip::VERSION)
    expect(root["purl"]).to eq("pkg:gem/omnizip@#{Omnizip::VERSION}")
  end

  it "lists every gemspec runtime dependency" do
    gemspec = Gem::Specification.load(gemspec_path)
    names = components.map { |component| component["name"] }
    gemspec.runtime_dependencies.each do |dependency|
      expect(names).to include(dependency.name)
    end
  end

  it "lists the native Rust extension and engine crates" do
    cargo_names = components
      .select { |component| component["purl"].to_s.start_with?("pkg:cargo/") }
      .map { |component| component["name"] }
    expect(cargo_names).to include("omnizip", "formats_native",
                                   "extraction_native")
  end

  it "keeps bom-ref and purl values unique" do
    refs = components.map { |component| component["bom-ref"] }
    purls = components.map { |component| component["purl"] }
    expect(refs.uniq).to eq(refs)
    expect(purls.uniq).to eq(purls)
  end
end
