# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in omnizip.gemspec
gemspec

# For spec testing
gem "csv"
gem "rake"
gem "rspec"
gem "rspec-its"
# Build the native extensions (cabriolet_native, excavate_native)
gem "rake-compiler"
gem "rb_sys"
# Pinned: CI resolves dependencies fresh (no lockfile), and rubocop
# 1.91 changed Metrics/BlockLength scoping + plugin loading, which
# resurrected ~190 dormant spec offenses and crashes on the inherited
# oss-guides `standard-custom` require. Re-pin after triage upstream.
gem "rubocop", "1.90.0"
# rubocop's plugin loader auto-declares this via standard's
# default_lint_roller_plugin metadata where the gem is present; on
# runners without it the require crashes rubocop outright. Ship it in
# the bundle so the load always resolves (its plugin is inert without
# a .standard.yml).
gem "rubocop-performance"
gem "rubocop-rake"
gem "rubocop-rspec"
gem "thor"

# Parallel processing with Fractor
gem "fractor"

# Documentation pipeline (rake docs:build) lives in its own bundle —
# gemfiles/docs.gemfile. The renderer ceradoc-html pins marcel ~> 1.0,
# which cannot share a bundle with the gem's marcel floor, so the docs
# toolchain is deliberately kept out of this Gemfile.
