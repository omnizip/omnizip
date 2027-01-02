# frozen_string_literal: true

require "bundler/gem_tasks"

# The cross-build dock (rb-sys-dock) falls back to plain `rake native:* gem`
# without the bundle when `bundle install` cannot resolve the runtime deps on
# a preview Ruby, so the test/doc-only task definitions are optional here.
begin
  require "rspec/core/rake_task"

  RSpec::Core::RakeTask.new(:spec)
rescue LoadError
  nil
end

begin
  require "rubocop/rake_task"

  RuboCop::RakeTask.new
rescue LoadError
  nil
end

# The native Rust extensions (formats_native, extraction_native):
# rake-compiler drives the compile, and the cross-gem dock derives the
# native:<platform> tasks from RUBY_TARGET. The docs bundle
# (gemfiles/docs.gemfile) does not include rake-compiler and only runs
# docs:build, so the task definitions are skipped when it is absent.
# Require rake/extensiontask first: rb_sys/extensiontask aborts with
# SystemExit (not LoadError) when rake-compiler is missing, even when
# rb_sys itself is visible on the load path.
begin
  require "rake/extensiontask"
  require "rb_sys/extensiontask"
rescue LoadError
  nil
end

if defined?(RbSys::ExtensionTask)
  gemspec = Gem::Specification.load("omnizip.gemspec")

  RbSys::ExtensionTask.new("formats_native", gemspec) do |ext|
    ext.lib_dir = "lib/omnizip/formats"
  end

  RbSys::ExtensionTask.new("extraction_native", gemspec) do |ext|
    ext.lib_dir = "lib/omnizip/extraction"
  end

  # rb_sys registers one shared "rb_sys:env:default" task per ExtensionTask
  # that sets RB_SYS_CARGO_MANIFEST_DIR with ||=; with two extensions the
  # first one wins and the second compiles the wrong crate. Let each
  # extconf's generated Makefile keep its own manifest default instead.
  Rake::Task["rb_sys:env:default"].clear_actions
  task "rb_sys:env:default" do
    ENV["RB_SYS_CARGO_TARGET_DIR"] ||= File.expand_path("target")
    ENV["RB_SYS_CARGO_PROFILE"] ||= "release"
  end
end

desc "Build the source gem for the RUBY platform"
task "gem:native:any" => %w[build]

# Load custom rake tasks
Dir["lib/tasks/*.rake"].each { |task| load task }

task default: %i[spec rubocop]
