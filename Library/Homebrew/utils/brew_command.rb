# typed: strict
# frozen_string_literal: true

require "system_command"

module Utils
  module BrewCommand
    sig { params(args: T.any(String, Pathname)).void }
    def self.run!(*args)
      SystemCommand.safe_system(HOMEBREW_BREW_FILE, args:)
    end
  end
end
