# Security assurance — omnizip Ruby gem

- **Disclosure and advisories**: see `SECURITY.md` and the central
  [security advisories and CVD runbook](https://github.com/omnizip/omnizip-rs/blob/main/docs/security-advisories.md).
  Published advisories for this repository:
  <https://github.com/omnizip/omnizip/security/advisories>.
- **SBOM**: `sbom/omnizip.cdx.json` is a CycloneDX 1.5 inventory of the gem's
  runtime dependency closure resolved from `omnizip.gemspec` and
  `Gemfile.lock` (Ruby gems) plus the native Rust extension workspace from
  `Cargo.lock` (`formats_native`, `extraction_native`, the `omnizip` engine
  crate and their dependencies). The precompiled platform gems vendor the
  `omnizip-ffi` cdylib built from the same engine version, so the engine
  components are covered by the same inventory. `scripts/generate_sbom.py`
  regenerates it and `scripts/validate_sbom.py` validates the structure;
  `.github/workflows/sbom.yml` runs both, checks the committed root component
  and uploads the SBOM artifact on release tags, relevant pull requests and
  manual dispatch. `spec/security/sbom_spec.rb` checks the committed file in
  the regular test suite.
- **Release provenance**: the `release.yml` `platform-publish` job installs
  RubyGems 4.1.4 and `sigstore-cli` 0.3.0, signs each platform gem with the
  GitHub Actions OIDC identity (`sigstore-cli sign`), and pushes it with
  `gem push --attestation` under RubyGems Trusted Publishing. Each pushed gem
  is verified through `https://rubygems.org/api/v1/attestations/<full-name>.json`.
  The plain `ruby` platform gem is pushed by the shared `metanorma/ci` release
  workflow; whether it carries a Sigstore attestation depends on that
  workflow's RubyGems version. The cross-registry verifier
  `scripts/verify_release_provenance.py` in `omnizip-rs` reports the
  per-artifact attestation counts.
- **OpenSSF Scorecard**: `.github/workflows/scorecard.yml` runs the OpenSSF
  Scorecard analysis on `main`, weekly and on branch-protection changes and
  uploads SARIF to GitHub code scanning; results appear at
  <https://scorecard.dev/viewer/?uri=github.com/omnizip/omnizip> after the
  workflow first runs on `main`.
- **OSS-Fuzz**: the staged OSS-Fuzz project files for the shared Rust engine
  live in
  [`omnizip-rs/oss-fuzz`](https://github.com/omnizip/omnizip-rs/tree/main/oss-fuzz);
  OSS-Fuzz onboarding requires acceptance by the external `google/oss-fuzz`
  project and has not been submitted.

## Local verification

```bash
bundle lock
python3 scripts/generate_sbom.py --check sbom/omnizip.cdx.json --output /tmp/omnizip.cdx.json
python3 scripts/validate_sbom.py --min-components 1 sbom/omnizip.cdx.json
```
