# frozen_string_literal: true

# Build per-platform gems that vendor a prebuilt omnizip-ffi cdylib
# and, where available, the cross-compiled magnus extensions
# (cabriolet_native, excavate_native), so `gem install omnizip` gives
# Rust acceleration with zero compilation on every platform we ship.
#
#   # after downloading the release-binary artifacts:
#   gh release download omnizip-ffi-v0.21.108 -R omnizip/omnizip-rs \
#     -p 'libomnizip_ffi-*.tar.gz' -D artifacts
#   # and the cross-gem platform gems built by oxidize-rb/actions/cross-gem:
#   #   cross/omnizip-<version>-<rubygems platform>.gem
#   bundle exec rake platform_gems:build DIR=artifacts CROSS=cross
#
# Each target tarball maps to one rubygems platform; the built gems
# land in pkg/. The plain `ruby` platform gem keeps shipping without
# a binary (pure-Ruby core; OMNIZIP_NO_RUST=1 disables the tier).
#
# Cross-gem coverage: every platform present in CROSS gets the
# precompiled cabriolet_native + excavate_native binaries; a platform
# without a cross-built gem (e.g. x64-mingw32, whose newest Ruby is
# outside the cross-gem ABI set, or an ABI rake-compiler-dock does not
# support) falls back to the pure-Ruby readers with the vendored cdylib
# still present and extensions cleared, so installs build nothing.

# rust target → rubygems platform (keep in sync with
# omnizip-rs .github/workflows/release-binary.yml)
PLATFORM_GEM_TARGETS = {
  "x86_64-unknown-linux-gnu" => "x86_64-linux",
  "aarch64-unknown-linux-gnu" => "aarch64-linux",
  "arm-unknown-linux-gnueabihf" => "arm-linux",
  "x86_64-unknown-linux-musl" => "x86_64-linux-musl",
  "aarch64-unknown-linux-musl" => "aarch64-linux-musl",
  "arm-unknown-linux-musleabihf" => "arm-linux-musl",
  "aarch64-apple-darwin" => "arm64-darwin",
  "x86_64-apple-darwin" => "x86_64-darwin",
  "x86_64-pc-windows-msvc" => "x64-mingw-ucrt",
  "aarch64-pc-windows-msvc" => "aarch64-mingw-ucrt",
  "x86_64-pc-windows-gnu" => "x64-mingw32",
}.freeze

namespace :platform_gems do
  desc "Build one platform gem: TARGET=<rust target> DYLIB=<cdylib path> [CROSS_GEM=<gem>]"
  task :one do
    target = ENV.fetch("TARGET") { abort "TARGET=<rust target> required" }
    dylib = ENV.fetch("DYLIB") { abort "DYLIB=<cdylib path> required" }
    platform = PLATFORM_GEM_TARGETS[target] or abort "unknown target #{target} (see lib/tasks/platform_gems.rake)"
    cross_gem = ENV.fetch("CROSS_GEM", nil)
    out = with_cross_root(cross_gem) do |cross_root|
      build_platform_gem(platform, dylib, nil, cross_root)
    end
    puts "built: #{out}"
  end

  desc "Build platform gems for every tarball in DIR=libomnizip_ffi-<target>.tar.gz [CROSS=<dir>]"
  task :build do
    dir = ENV.fetch("DIR") { abort "DIR=<artifacts dir> required" }
    cross_dir = ENV.fetch("CROSS", nil)
    # Snapshot the pristine file list once. Gem::Specification.load
    # caches by path and returns the SAME object on every call, so a
    # per-call load + files += would leak the previous platform's
    # cdylib into the next gem.
    gem_root = File.expand_path("../..", __dir__)
    base_spec = Gem::Specification.load(File.join(gem_root, "omnizip.gemspec"))
    abort "omnizip.gemspec failed to load" unless base_spec
    base_files = base_spec.files.select { |rel| File.file?(File.join(gem_root, rel)) }.freeze

    Dir.glob(File.join(dir, "libomnizip_ffi-*.tar.gz")).each do |tarball|
      target = File.basename(tarball, ".tar.gz").delete_prefix("libomnizip_ffi-")
      platform = PLATFORM_GEM_TARGETS[target] or abort "no rubygems platform mapping for #{target}"
      require "tmpdir"
      Dir.mktmpdir do |tmp|
        binary = extract_binary(tarball, tmp)
        cross_gem = find_cross_gem(cross_dir, platform)
        if cross_gem
          cross_root = extract_cross_gem(cross_gem, tmp)
          out = build_platform_gem(platform, binary, base_files, cross_root)
        else
          warn "platform_gems: no precompiled cross-gem for #{platform}; " \
               "building pure-Ruby fallback (extensions cleared)"
          out = build_platform_gem(platform, binary, base_files, nil)
        end
        puts "built: #{out} (#{File.size(out)} bytes)"
      end
    end
  end

  desc "Push every already-built platform gem under pkg/ to rubygems (idempotent)"
  task :release do
    require "rake"
    require "rubygems/package"
    gem_root = File.expand_path("../..", __dir__)
    pkg = File.join(gem_root, "pkg")
    gems = Dir.glob(File.join(pkg, "omnizip-*.gem"))
    abort "no platform gems under #{pkg} — run platform_gems:build first" if gems.empty?

    # Pushes only what's already built in pkg/. Invoked by the
    # platform-gem push job, which dispatches the trusted
    # release.yml with next_version=skip + release_command override
    # so the cimas reusable workflow authenticates via the
    # already-trusted OIDC configuration and runs this task verbatim.
    #
    # Idempotent against re-push of an already-published version
    # (cimas reusable handles "already been pushed" via the
    # gem-idempotent-push-guard action).
    gems.each do |path|
      puts "pushing #{File.basename(path)}"
      run_gem_push(path)
    end
  end

  def extract_binary(tarball, tmp)
    system("tar", "-xzf", tarball, "-C", tmp) or abort "tar failed for #{tarball}"
    Dir.glob(File.join(tmp, "*")).first or abort "empty tarball #{tarball}"
  end

  def find_cross_gem(cross_dir, platform)
    return nil if cross_dir.nil? || cross_dir.empty?

    Dir.glob(File.join(cross_dir, "omnizip-*-#{platform}.gem")).min
  end

  def extract_cross_gem(gem_path, tmp)
    require "rubygems/package"
    dest = File.join(tmp, "cross")
    Gem::Package.new(gem_path).extract_files(dest)
    dest
  end

  def with_cross_root(gem_path)
    return yield(nil) if gem_path.nil? || gem_path.empty?

    require "tmpdir"
    Dir.mktmpdir do |tmp|
      return yield(extract_cross_gem(gem_path, tmp))
    end
  end

  def run_gem_push(path)
    require "rubygems/command/push_command"
    cmd = Gem::Command::PushCommand.new
    cmd.invoke("push", path)
  rescue StandardError => e
    raise if !/already been pushed|Repushing of gem versions is not allowed/i.match?(e.message)

    warn "skip (already published): #{File.basename(path)}"
  end

  # Stage the gem files plus the vendored cdylib, flip the gemspec
  # platform, and build. When a cross-built platform gem is supplied,
  # its extracted tree is the staging base (it already carries the
  # precompiled cabriolet_native/excavate_native binaries); otherwise
  # the tracked source files are used and ext/ is dropped so the
  # install never attempts a compile. `base_files` is the pristine
  # gemspec file list (frozen); we ASSIGN a fresh list every call
  # rather than mutating via +=, because Gem::Specification.load
  # hands back a cached object.
  def build_platform_gem(platform, dylib, base_files = nil, cross_root = nil)
    require "fileutils"
    require "rubygems/package"
    require "tmpdir"

    gem_root = File.expand_path("../..", __dir__)
    spec = Gem::Specification.load(File.join(gem_root, "omnizip.gemspec"))
    abort "omnizip.gemspec failed to load" unless spec
    base_files ||= spec.files.select { |rel| File.file?(File.join(gem_root, rel)) }

    if cross_root
      source_root = cross_root
      files = Dir.glob(File.join(cross_root, "**", "*"))
        .select { |path| File.file?(path) }
        .map { |path| path.delete_prefix("#{cross_root}/") }
        .sort
    else
      source_root = gem_root
      files = base_files.reject { |rel| rel.start_with?("ext/") }
    end

    Dir.mktmpdir do |tmp|
      stage = File.join(tmp, "stage")
      files.each do |rel|
        dst = File.join(stage, rel)
        FileUtils.mkdir_p(File.dirname(dst))
        FileUtils.cp(File.join(source_root, rel), dst)
      end

      vendored = "vendor/libomnizip_ffi#{File.extname(dylib)}"
      FileUtils.mkdir_p(File.join(stage, "vendor"))
      FileUtils.cp(dylib, File.join(stage, vendored))
      abort "staged cdylib missing: #{vendored}" unless File.file?(File.join(stage, vendored))

      spec.platform = Gem::Platform.new(platform)
      spec.files = files + [vendored]
      spec.extensions = []
      spec.test_files = []

      Dir.chdir(stage) do
        Gem::Package.build(spec)
      end
      built = Dir.glob(File.join(stage, "omnizip-*.gem")).first or
        abort "gem build produced nothing for #{platform}"
      FileUtils.mkdir_p(File.join(gem_root, "pkg"))
      FileUtils.mv(built, File.join(gem_root, "pkg", File.basename(built)))
      File.join(gem_root, "pkg", File.basename(built))
    end
  end
end
