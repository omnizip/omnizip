# frozen_string_literal: true

module Omnizip
  module Formats
    module Commands
      autoload :BaseCommandHandler, "omnizip/formats/cli/base_command_handler"
      autoload :CommandDispatcher, "omnizip/formats/cli/command_dispatcher"
      autoload :CommandRegistry, "omnizip/formats/cli/command_registry"
    end
  end
end
