# frozen_string_literal: true

module Omnizip
  module Formats
    VERSION = begin
      require "omnizip/version" unless defined?(Omnizip::VERSION)
      Omnizip::VERSION
    end
  end
end
