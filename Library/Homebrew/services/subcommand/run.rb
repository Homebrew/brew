# typed: strict
# frozen_string_literal: true

require "abstract_subcommand"

require "services/cli"
module Homebrew
  module Cmd
    class Services < Homebrew::AbstractCommand
      class RunSubcommand < Homebrew::AbstractSubcommand
        Context = type_member { { fixed: NilClass } }
        Targets = type_member { { fixed: T::Array[Homebrew::Services::FormulaWrapper] } }

        subcommand_args do
          usage_banner <<~EOS
            `brew services run` (<formula>|`--all`) [`--file=`<path>]:
            Run <formula> as your own user without registering it at login.
          EOS
          named_args :service
          flag "--file=",
               description: "Use the service file from this location to `run` the service."
          switch "--all",
                 description: "Run all services as your own user without registering them at login."
        end

        sig { override.void }
        def run
          Homebrew::Services::Cli.check!(targets)
          Homebrew::Services::Cli.run(targets, args.file, verbose: args.verbose?)
        end
      end
    end
  end
end
