# Ruby 4.1 platform-gem ABI and Ractor::Port verification

This page documents how the shipped Ruby gems are checked against the
running Ruby ABI, the Ruby 4.0/4.1 `Ractor::Port` smoke, the
JRuby/TruffleRuby fallback, and the rb-sys/Ruby 4.1 native-extension
blocker that affected the wider gem fleet.

## Verification script

`.github/scripts/verify_platform_gem_abi.rb` runs against an **installed**
`omnizip` gem (platform gem or source gem) and checks:

1. **Native ABI bundles** — on CRuby, for both
   `lib/omnizip/formats/<abi>/` and `lib/omnizip/extraction/<abi>/`,
   that a compiled extension binary (`.so`, `.bundle` or `.dll`) exists
   for the running Ruby's `major.minor` ABI. With
   `OMNIZIP_EXPECT_PRECOMPILED_ABI=1` (set by the CI platform-gem smoke
   jobs) a missing bundle is a hard failure; without it a pre-release
   Ruby or a gem built for another ABI set reports the fallback instead
   of failing. When a matching bundle exists (or strict mode is on), both
   `Omnizip::Formats::Native.available?` and
   `Omnizip::Extraction::Native.available?` must be true.
2. **Rust cdylib** — the vendored cdylib loads, the binding layer is
   `ffi` (never Fiddle), the `dylib_version` symbol is present, and a
   `zlib` round-trip through `Library.instance` succeeds.
3. **Ractor parallel smoke** — on CRuby with Ractor support, two worker
   Ractors each round-trip a shareable payload through
   `Omnizip::Algorithms::Deflate` and must produce bytes identical to the
   main Ractor. Ruby 4.0/4.1 deliver the result through `Ractor::Port`
   (`port.receive`, worker `out <<`) and close the port; Ruby 3.3/3.4
   use `Ractor#value`/`take`. The Windows Ruby 3.4 combination is skipped
   for the same reason as the RSpec suite (known Ractor instability under
   the full suite), and `OMNIZIP_SKIP_RACTOR_SMOKE=1` can skip it
   explicitly.
4. **No-Ractor engines** — JRuby and TruffleRuby have no `Ractor` API;
   the script reports the engine, runs a pure-Ruby Deflate round-trip,
   and finishes successfully instead of failing on absent Ractors.

Run it locally against an installed gem with:

```bash
ruby .github/scripts/verify_platform_gem_abi.rb
# platform-gem CI gate (both native bundles required for this ABI):
OMNIZIP_EXPECT_PRECOMPILED_ABI=1 ruby .github/scripts/verify_platform_gem_abi.rb
```

It exits non-zero on any failed assertion.

## Where it runs in CI

- `.github/workflows/gem-build.yml` — the six platform-gem smoke legs
  (`smoke`) install the assembled platform gem and run the script with
  `OMNIZIP_EXPECT_PRECOMPILED_ABI=1`. Two Ruby 4.1 legs (`x86_64-linux`
  on `ubuntu-latest` and `arm64-darwin` on `macos-15`) exercise the
  Ruby 4.1 ABI and `Ractor::Port` path in addition to the default 3.4
  legs. The cross-gem assertion now requires a Ruby 4.1 native binary in
  both `formats` and `extraction`.
- `.github/workflows/shipped-audit.yml` — after installing the published
  gem from rubygems.org on each runner (including the two Ruby 4.1 legs),
  the script re-verifies ABI bundles and the Ractor smoke strictly.
- `.github/workflows/build.yml` and the gem-build `smoke-jruby` job — the
  JRuby leg runs the script with the fetched cdylib to prove the
  no-Ractor fallback on a JVM engine.
- `spec/omnizip/ractor_port_spec.rb` — the RSpec `Ractor::Port` smoke
  runs in the normal suite matrix (`build.yml`, Ruby 3.3/3.4/4.0/4.1).

## Ractor::Port matrix

| Ruby | `Ractor::Port` | Result channel | Preload needed |
|---|---|---|---|
| 3.3 CRuby | no | `Ractor#take`/`value` | `Omnizip.preload_for_ractor!` |
| 3.4 CRuby | no | `Ractor#take`/`value` | no (Windows 3.4 spec gate) |
| 4.0 CRuby | yes | `Ractor::Port` (`<<`/`send`, `receive`, `close`) | no |
| 4.1 CRuby | yes | `Ractor::Port` + Ractor-local GC | no |
| JRuby / TruffleRuby | no Ractor API | threads / pure-Ruby fallback | n/a |

`spec/omnizip/ractor_port_spec.rb` skips its Port examples on Rubies
without `Ractor::Port` (Ruby 3.3/3.4), and skips all examples when
`defined?(Ractor)` is false (JRuby/TruffleRuby). It also checks that a
Ractor can run `GC.start` and round-trip codec data.

## JRuby and TruffleRuby fallback

JRuby and TruffleRuby do not implement Ractor. Omnizip's runtime data is
per-Ractor through `Omnizip::Context`, which still works in the main
thread on those engines; `Omnizip::Parallel::ThreadPool` and the
`Omnizip::Parallel` facade provide concurrency through ordinary threads,
and the `ffi` cdylib binding (or the pure-Ruby core when no cdylib is
available) carries codec work. `Omnizip.preload_for_ractor!` is only
required for Ruby 3.3 worker Ractors. The JRuby CI smoke job builds and
installs the ruby-platform gem, loads the released cdylib, and runs
`verify_platform_gem_abi.rb`, which prints the no-Ractor fallback result
and validates the pure-Ruby Deflate round-trip. TruffleRuby is not part
of the CI matrix; the same `defined?(Ractor)` guards apply.

## rb-sys / Ruby 4.1 native-extension ABI notes

The fleet-wide Ruby 4.1 native-extension blocker was tracked in
`fontist/fontist#642` (closed): crates.io `rb-sys 0.9.130` predated
Ruby 4.1 (builds failed with an incomplete `rb_matchext_struct` type),
and rb-sys-dock had no Ruby 4.1 images, which also blocked `fontisan`
and `extract_ttc`. The parsanol fix moved rb-sys main to `abec4877` and
published `parsanol 1.8.20.3`.

In this repository:

- `.github/workflows/build.yml` sets
  `RB_SYS_STABLE_API_COMPILED_FALLBACK: "1"` on the test matrix so the
  Ruby 4.1 legs compile rb-sys's stable-API bindings from the installed
  Ruby headers when a dependency has no 4.1 platform gem yet (the source
  path used by lutaml-model 0.12.48+).
- `.github/workflows/gem-build.yml` builds native extensions on
  rake-compiler-dock 1.13.0 (released 2026-12-26, first with Ruby 4.1.0
  final ABI 8 cross rubies), using the rb-sys docker files at
  `89f7dd9` with the dock tag moved from the preview1 `1.13.0.rc1` base
  to `1.13.0`; the preview1 base carries ABI 5, loads on released 4.1 and
  aborts on missing symbols. Windows Ruby 4.1 needs magnus 0.9.5 (the
  0.9.4 `c_long` cast broke on the dock's 64-bit `rb_len_t`); the gem
  builds from the same 1.13.0 dock image and asserts the 4.1 binary is
  present in both native extensions.
- `omnizip.gemspec` floors `rb_sys ~> 0.9.130` and requires `lutaml ~> 0.12`
  alongside `moxml ~> 0.7` (fresh resolution takes lutaml 0.12.90+, which
  needs moxml 0.7; lutaml 0.12.48 was the first release built without the
  preview1 Ruby 4.1 platform leg, see the gemspec comment and #236).
- Ruby 4.1.0 final changed the native ABI relative to the preview1
  builds (ABI 8 vs ABI 5). A release Ruby compiles no ABI gate, so a
  native binary built from a preview would load and then abort; the
  verification script checks that the bundle for the running ABI exists
  and loads, and the CI 4.1 smoke legs are the guard.

## Limits and boundaries

- Windows Ruby 4.1 runner images are not published by ruby/setup-ruby
  yet; `build.yml` excludes those two legs and gem-build's 4.1 smoke
  legs are Linux and macOS only. The Windows platform gems still build
  their 4.1 native binaries on the dock and are asserted in the gem
  contents.
- TruffleRuby is not run in CI (only JRuby); its fallback relies on the
  same no-Ractor code path and should be verified manually if it is
  added to the support matrix.
- The external `fontist` issue is downstream context only; this
  repository does not file, comment on, or modify third-party trackers.
  Track new rb-sys/magnus releases in this repository's dependency
  floors and dock pins.
- The Ractor smoke in the verification script runs on the installed gem;
  the full Ractor behaviour suite stays in `spec/omnizip/ractor_spec.rb`,
  `ractor_parallel_spec.rb` and `ractor_port_spec.rb`. The benchmark and
  Ruby 4.1 Ractor-local GC notes live in `docs/ractor-ruby-4.1.md`
  (added by the companion #277 change).
