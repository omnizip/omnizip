# frozen_string_literal: true

require_relative "lib/omnizip/version"

Gem::Specification.new do |spec|
  spec.name = "omnizip"
  spec.version = Omnizip::VERSION
  spec.authors = ["Ribose Inc."]
  spec.email = ["open.source@ribose.com"]

  spec.summary = "Multi-format compression and extraction library"
  spec.description = <<~DESC
    Omnizip is an extractor/compressor library that implements a comprehensive set
    of data compression algorithms and archive formats, in pure Ruby.
    Supports LZMA, ZIP, 7z, RAR, XZ, CPIO, ISO 9660, PAR and other archive
    formats, including CAB, CHM, HLP, LIT, KWAJ, SZDD, OAB and InstallShield,
    with recursive archive extraction as a separate feature.
  DESC
  spec.homepage = "https://github.com/omnizip/omnizip"
  spec.license = "LGPL-2.1-or-later"
  spec.required_ruby_version = ">= 3.2.0"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["engine_version"] = Omnizip::ENGINE_VERSION

  # The Rust extensions (rb-sys/magnus) define Omnizip::Formats::Native
  # and Omnizip::Extraction::Native. Both extconf scripts degrade to a no-op Makefile
  # when a Rust toolchain is unavailable or a pure-Ruby backend is
  # requested, so the source gem installs on any platform/engine.
  spec.extensions = [
    "ext/formats_native/extconf.rb",
    "ext/extraction_native/extconf.rb",
  ]

  # Specify which files should be added to the gem
  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(
    %w[git ls-files -z], chdir: __dir__, err: IO::NULL
  ) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[bin/ test/ spec/ features/ script/ .git .travis
                          .circleci appveyor target/ vendor/]) ||
        f.include?("/target/") ||
        f.match?(/\.(dll|so|dylib|lib|bundle)\Z/)
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  spec.add_dependency "base64", "~> 0.3.0"
  spec.add_dependency "bindata", "~> 3.0.1"
  # The cdylib's only binding layer (leptris-ruby precedent for the
  # hard dep): JRuby/TruffleRuby bundle ffi and MRI installs it. The
  # in-gem native extensions reach the same engine through the direct
  # C ABI; Fiddle is deliberately not used (slower, Ractor-unsafe).
  spec.add_dependency "ffi", "~> 1.17.4"
  spec.add_dependency "fractor", "~> 0.1.11"
  # Lutaml::Model backs Omnizip::Models and the format specifications.
  # Track the lutaml 0.12 minor line alongside moxml ~> 0.7 (lutaml
  # releases that allow moxml 0.7 are required for fresh resolution).
  # 0.12.29 is the first release whose schema metadata is Ractor-shareable
  # (earlier releases keep it in class instance variables and Proc
  # defaults, so every model raises Ractor::IsolationError in a worker);
  # before 0.8 the :symbol attribute type is unregistered as well.
  # Releases before 0.12.48 carried the preview1 Ruby 4.1 platform leg
  # (0.12.44 and 0.12.47 shipped 4.1/ bundles cross-built from the dock
  # image's 4.1.0-preview1, ABI 5; a release Ruby compiles no ABI gate, so
  # on 4.1.0 final the native plan lane loaded and segfaulted, #236).
  spec.add_dependency "lutaml", "~> 0.12"
  spec.add_dependency "marcel", "~> 2.1.0"
  spec.add_dependency "moxml", "~> 0.7"
  # Build/runtime dependency of the native extensions (extconf requires
  # rb_sys/mkmf at source-gem install time).
  spec.add_dependency "rb_sys", "~> 0.9.130"
  spec.add_dependency "rexml", "~> 3.4.5"
  spec.add_dependency "thor", "~> 1.5.0"
end
