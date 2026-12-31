# Ruby 4.1 Ractor-local GC and Omnizip parallel compression

Ruby 4.1 (released 2026-12-25) adds **Ractor-local GC** and stops printing
the experimental warning for `Ractor.new`. Omnizip has shipped Ruby 4.1
platform gems and Ractor-safe codecs/archives since the Context
architecture landed; this page records the runtime story, the repeatable
benchmark, and the limits.

## Runtime story

- Every piece of mutable Omnizip state lives on the current Ractor's
  `Omnizip::Context` (`Omnizip.context`). Global read-only data — frozen
  lookup tables, constants, class definitions — is shared by all Ractors.
- Every compression tier works inside a Ractor: the Rust cdylib through a
  per-Ractor `ffi` handle, the magnus native extensions (marked
  Ractor-safe), and the pure-Ruby codecs (PPMd7 included). Registrations,
  configuration, native probe results and caches are per-Ractor.
- Ruby 4.1's Ractor-local GC lets each Ractor collect its own heap
  instead of synchronising on a single VM-wide GC. Allocation-heavy
  parallel codec work (the pure-Ruby codecs and archive readers/writers)
  is the workload that benefits most; work whose time is spent inside a
  native call with no allocations is bounded by the worker count and the
  tier, not by GC.
- `Ractor::Port` and `Ractor#value` are available on Ruby 4.0 and 4.1;
  Ruby 3.3/3.4 workers use `take`/`value` and need
  `Omnizip.preload_for_ractor!` on 3.3. The companion #278 change adds
  `docs/ruby-4.1-platform-gem-abi.md` with the ABI verification and
  JRuby/TruffleRuby fallback notes.

## Running the benchmark

The benchmark lives at `benchmark/ractor_benchmark.rb` and uses only the
standard library plus this checkout (no new dependencies):

```bash
# default: zstd, deflate and gzip codecs; zip and tar archives
bundle exec ruby benchmark/ractor_benchmark.rb

# quick smoke (small payloads, one iteration)
bundle exec ruby benchmark/ractor_benchmark.rb --quick

# Ruby 4.1 from a local install
~/.rubies/ruby-4.1.0/bin/ruby benchmark/ractor_benchmark.rb --quick

# explicit workload, JSON output for the website/blog run
bundle exec ruby benchmark/ractor_benchmark.rb \
  --workers 4 --payloads 8 --size 65536 --iterations 3 \
  --codecs zstd,deflate,gzip --archives zip,tar \
  --json ractor-4.1.json
```

`--codecs` accepts `zstd`, `deflate`, `lzma`, `lzma2`, `bzip2`, `ppmd7`
and `gzip`; `--archives` accepts `zip` and `tar`. `--iterations` defines
the timed repeats, `--workers` the Ractor count (clamped to the payload
count for each operation), and `--size`/`--payloads` the workload. The
script exits non-zero when the Ractor API is unavailable (JRuby,
TruffleRuby, or a Ruby built without Ractor).

### What is measured

- **Codec suites**: compress then decompress the same deterministic
  payload set. Serial runs every payload on the main Ractor; parallel
  splits the payloads into contiguous slices and runs one Ractor per
  slice. Workers return compressed bytes, so the script can assert that
  parallel output is byte-identical to serial output; decompression is
  verified against the original payload inside the workers.
- **Archive suites**: create one archive per payload (zip/tar) and
  extract one prebuilt archive per payload. Parallel time includes
  Ractor spawn/join; creation is verified by reading each archive entry
  back after the timed loop.
- **Methodology**: one untimed warm-up pass loads constants/handlers and
  creates a Ractor; `GC.start` runs before each timed sample; serial and
  parallel order alternates per iteration; reported figures are the
  median of the per-iteration samples (samples are included in the JSON).
  The environment block records Ruby version/description, engine,
  platform, CPU count, Omnizip version, and whether the Rust cdylib and
  magnus native extensions loaded.

### Expected numbers (and what is not claimed)

No speedup number is baked into this repository: results are
machine-specific and depend on:

- available cores versus `--workers` (oversubscription or
  `--workers 1` gives no parallel gain, and Ractor spawn cost can make
  small payloads slower in parallel);
- the active tier (precompiled Rust cdylib/native extensions versus the
  pure-Ruby fallback — the benchmark prints which tier loaded);
- payload size and compressibility, and codec allocation profile;
- Ruby version: Ruby 4.1's Ractor-local GC removes VM-wide GC
  contention, so the largest differences between 4.0 and 4.1 are
  expected on allocation-heavy parallel runs, not on near-empty loops.

Only rows where `consistent` is `true` should be published. Run the same
command on Ruby 4.0 and Ruby 4.1 on the same machine for a comparison,
and include the printed environment header (or JSON `environment`
block) with the numbers. Run on an otherwise idle machine: under heavy
CPU contention wall-clock samples can be dominated by scheduling stalls,
so the script alternates serial/parallel order and takes medians, but it
cannot correct for an overloaded host.

## Publishing results

The issue that tracks this work asks for results on the website/blog.
The website lives in the separate `omnizip.github.io` repository and is
not modified from this repository: publish the JSON environment plus the
measured table there after running the script on the target Ruby
4.0/4.1 environment. This repository provides the repeatable harness,
the methodology, and the runtime notes; it does not commit measured
claims from another machine.

## Limits

- JRuby and TruffleRuby have no Ractor API. Omnizip falls back to its
  pure-Ruby/core path and its thread pools there; the Ractor smoke specs
  skip automatically (`defined?(Ractor)` is false).
- Windows Ruby 3.4's Ractor runtime is unstable under the full spec
  suite; the parallel spec follows the existing platform gate from
  `spec/omnizip/ractor_spec.rb` and skips that combination.
- A Ractor cannot load arbitrary code on Ruby 3.3; call
  `Omnizip.preload_for_ractor!` on the main Ractor first.
- Format plugins and RubyGems lookup stay on the main Ractor;
  `preload_for_ractor!` snapshots and loads plugin files before workers
  start.
- Benchmarking is manual and not a CI gate (shared runners are noisy);
  CI runs the parallel spec as a correctness stress smoke only.
