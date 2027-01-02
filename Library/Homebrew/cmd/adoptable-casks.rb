# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "cask/cask"

module Homebrew
  module Cmd
    class AdoptableCasks < AbstractCommand
      cmd_args do
        description <<~EOS
          List candidates for `brew install --cask --adopt` on macOS.

          The scan matches manually installed apps without downloading or verifying them.
        EOS

        named_args :none
      end

      sig { override.void }
      def run
        puts Cask::Cask.adoptable.map(&:full_name).sort
      end
    end
  end
end
