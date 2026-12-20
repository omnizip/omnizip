# frozen_string_literal: true

#
# Copyright (C) 2024 Ribose Inc.
#
# This file is part of Omnizip.
#
# Omnizip is a pure Ruby port of 7-Zip compression algorithms.
# Based on the 7-Zip LZMA SDK by Igor Pavlov.
#
# This library is free software; you can redistribute it and/or
# modify it under the terms of the GNU Lesser General Public
# License as published by the Free Software Foundation; either
# version 2.1 of the License, or (at your option) any later version.
#
# See the COPYING file for the complete text of the license.
#

require "omnizip"
require "rspec/its"

require_relative "support/fresh_work_dir"
require_relative "support/silence_stream"

module SpecHelpers
  module_function

  # Check if an external command is available
  def command_available?(cmd)
    # Try to run the command with --version or similar harmless flag
    system("#{cmd} --version > #{File::NULL} 2>&1") ||
      system("#{cmd} -? > #{File::NULL} 2>&1") ||
      system("which #{cmd} > #{File::NULL} 2>&1") ||
      system("where #{cmd} > #{File::NULL} 2>&1")
  rescue Errno::ENOENT
    false
  end

  # Check if running on Windows
  def windows?
    Gem.win_platform?
  end

  # Check if unrar command is available
  # On Windows, WinRAR installs UnRAR.exe, on Unix it's just 'unrar'
  def unrar_available?
    return @unrar_available if defined?(@unrar_available)

    @unrar_available = if windows?
                         # On Windows, try UnRAR.exe first (WinRAR install location)
                         command_available?("UnRAR") ||
                           system("UnRAR > #{File::NULL} 2>&1")
                       else
                         command_available?("unrar")
                       end
  end

  # Get the unrar command name for the current platform
  def unrar_command
    windows? ? "UnRAR" : "unrar"
  end

  # Check if xz command is available
  def xz_available?
    return @xz_available if defined?(@xz_available)

    @xz_available = command_available?("xz")
  end
end

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  # Use documentation format for clearer output
  config.default_formatter = "doc" if config.files_to_run.one?

  # Print slow examples for debugging
  # config.profile_examples = 10
  # Run specs in random order to surface order dependencies
  config.order = :random
  Kernel.srand config.seed

  # Include helpers in all specs
  config.include SpecHelpers

  # Cabriolet specs live under spec/cabriolet; ensure command handlers
  # are always registered before each test (command_registry_spec
  # clears the registry in after hooks).
  config.before do
    require "cabriolet/cli" unless defined?(Cabriolet::CLI)

    Cabriolet::Commands::CommandRegistry.register_format(:cab, Cabriolet::CAB::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:chm, Cabriolet::CHM::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:szdd, Cabriolet::SZDD::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:kwaj, Cabriolet::KWAJ::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:hlp, Cabriolet::HLP::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:lit, Cabriolet::LIT::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(:oab, Cabriolet::OAB::CommandHandler)
    Cabriolet::Commands::CommandRegistry.register_format(
      :installshield,
      Cabriolet::InstallShield::CommandHandler,
    )
    # CLI specs invoking a command without --verbose leave the global
    # set to nil; reset so the default-value example is order-independent.
    Cabriolet.verbose = false
  end
end

# Cabriolet spec helper: fixture paths resolve under spec/cabriolet.
def fixture_path(*path)
  File.join(__dir__, "cabriolet", "fixtures", *path)
end
