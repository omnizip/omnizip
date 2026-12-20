# frozen_string_literal: true

module Cabriolet
  VERSION = begin
    Object.autoload(:Omnizip, "omnizip/version") unless defined?(Omnizip)
    Omnizip::VERSION
  end
end
