# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# Every constant a namespace advertises must resolve. An autoload entry
# whose file defines a different constant is a NameError waiting for the
# first caller — and fatal inside a Ruby 3.3 Ractor, which cannot load
# anything to recover. Walking the whole tree loads every file, so this
# also doubles as a clean-load check of lib/omnizip/**.
RSpec.describe "autoload integrity" do
  def namespaces_under(root, seen = {}.compare_by_identity)
    return [] if seen[root]

    seen[root] = true
    children = root.constants(false).filter_map do |name|
      value = root.const_get(name, false)
      value.is_a?(Module) && (value.name.to_s.start_with?("Omnizip") || value.equal?(root)) ? value : nil
    rescue StandardError, LoadError, NotImplementedError
      nil
    end
    [root] + children.flat_map { |child| namespaces_under(child, seen) }
  end

  it "resolves every constant listed under Omnizip" do
    broken = namespaces_under(Omnizip).flat_map do |mod|
      mod.constants(false).filter_map do |name|
        mod.const_get(name, false)
        nil
      rescue StandardError, LoadError, NotImplementedError => e
        "#{mod.name}::#{name}: #{e.class}: #{e.message.lines.first&.strip}"
      end
    end

    expect(broken.uniq).to be_empty
  end

  it "fails preload loudly on a stale autoload entry instead of swallowing it" do
    Dir.mktmpdir("omnizip-stale-autoload") do |dir|
      File.write(File.join(dir, "omnizip_stale_probe.rb"), "# defines no constant\n")
      $LOAD_PATH.unshift(dir)
      Omnizip.autoload(:StaleProbe, "omnizip_stale_probe")

      begin
        expect { Omnizip::Context.preload! }.to raise_error(NameError, /StaleProbe/)
      ensure
        if Omnizip.const_defined?(:StaleProbe, false)
          Omnizip.module_eval { remove_const :StaleProbe }
        end
        $LOAD_PATH.delete(dir)
      end
    end
  end

  it "autoloads the Parallel facade from the top-level namespace" do
    # This suite loads Parallel itself, so prove the entry point in a
    # fresh process the way a library consumer meets it.
    lib = File.expand_path("../../lib", __dir__)
    name = IO.popen([RbConfig.ruby, "-I", lib, "-e",
                     'require "omnizip"; print Omnizip::Parallel.name'], &:read)

    expect(name).to eq("Omnizip::Parallel")
  end

  it "keeps RubyGems lookups out of Ractor-reachable code" do
    files = Dir[File.expand_path("../../lib/omnizip/**/*.rb", __dir__)]
    expect(files).not_to be_empty
    offenders = files.select do |path|
      next false if path.end_with?("formats/plugin_manager.rb")

      File.read(path).match?(/Gem\.(find_files|path|suffixes|dir|win_platform\?)/)
    end

    expect(offenders).to be_empty
  end
end
