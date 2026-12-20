# frozen_string_literal: true

module Excavate
  VERSION = begin
    Object.autoload(:Omnizip, "omnizip/version") unless defined?(Omnizip)
    Omnizip::VERSION
  end
end
