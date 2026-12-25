# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "shell_command"

module Homebrew
  module Cmd
    class Repository < AbstractCommand
      include ShellCommand

      sig { override.returns(String) }
      def self.command_name = "--repository"

      cmd_args do
        description <<~EOS
          Show the location of Homebrew's `git`(1) repository.
          With a tap name, show the directory for <user>`/`<repo>.
        EOS

        named_args :tap
      end
    end
  end
end
