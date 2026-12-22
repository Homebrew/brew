# typed: strict
# frozen_string_literal: true

require "abstract_command"

module Homebrew
  module Cmd
    class Cellar < AbstractCommand
      sig { override.returns(String) }
      def self.command_name = "--cellar"

      cmd_args do
        description <<~EOS
          Show the Cellar this installation uses. Homebrew uses `$(brew --repository)/Cellar`
          if it exists and `$(brew --prefix)/Cellar` otherwise.

          With a <formula> name, show its directory in the Cellar without a version number.
        EOS

        named_args :formula
      end

      sig { override.void }
      def run
        if args.no_named?
          puts HOMEBREW_CELLAR
        else
          puts args.named.to_resolved_formulae.map(&:rack)
        end
      end
    end
  end
end
