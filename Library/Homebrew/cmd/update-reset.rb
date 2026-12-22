# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "shell_command"

module Homebrew
  module Cmd
    class UpdateReset < AbstractCommand
      include ShellCommand

      cmd_args do
        description <<~EOS
          Fetch and reset the specified repositories. With no arguments, reset Homebrew
          and all taps. Homebrew itself may reset to a release tag.

          *Save your work first.* This discards local changes and can remove commits
          from the branch being reset.
        EOS

        named_args :repository
      end
    end
  end
end
