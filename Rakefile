# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

require "rubocop/rake_task"

RuboCop::RakeTask.new

# The native Rust extensions (microsoft_native, nested_native):
# rake-compiler drives the compile, and the cross-gem dock derives the
# native:<platform> tasks from RUBY_TARGET. The docs bundle
# (gemfiles/docs.gemfile) does not include rb_sys and only runs
# docs:build, so the task definitions are skipped when it is absent.
begin
  require "rb_sys/extensiontask"
rescue LoadError
  nil
end

if defined?(RbSys::ExtensionTask)
  gemspec = Gem::Specification.load("omnizip.gemspec")

  RbSys::ExtensionTask.new("microsoft_native", gemspec) do |ext|
    ext.lib_dir = "lib/omnizip/formats"
  end

  RbSys::ExtensionTask.new("nested_native", gemspec) do |ext|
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
