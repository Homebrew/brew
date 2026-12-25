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
          and all taps. Homebrew itself resets to its latest release tag, or to
          `origin/HEAD` in developer mode.

          *Note:* this discards uncommitted changes and commits on the branch being
          reset. To keep them, commit them to a new branch first.
        EOS

        named_args :repository
      end
    end
  end
end
