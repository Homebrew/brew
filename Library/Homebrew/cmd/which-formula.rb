# typed: strict
# frozen_string_literal: true

# License: MIT
# The license text can be found in Library/Homebrew/command-not-found/LICENSE

require "abstract_command"
require "api"
require "shell_command"

module Homebrew
  module Cmd
    class WhichFormula < AbstractCommand
      include ShellCommand

      cmd_args do
        description <<~EOS
          List formulae that provide a <command>.
        EOS
        switch "--explain",
               description: "Show how to install <command> with Homebrew."
        named_args :command, min: 1
      end
    end
  end
end
