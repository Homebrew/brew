# typed: strict
# frozen_string_literal: true

require "utils/shell"

require "abstract_subcommand"

require "English"
require "exceptions"
require "extend/ENV"
require "utils"
require "PATH"
require "utils/output"
module Homebrew
  module Cmd
    class Bundle < Homebrew::AbstractCommand
      class ExecSubcommand < Homebrew::AbstractSubcommand
        Context = type_member { { fixed: SubcommandContext } }
        Targets = type_member { { fixed: NilClass } }

        subcommand_args do
          usage_banner <<~EOS
            `brew bundle exec` [`--check`] [`--no-secrets`] [`--sandbox=`<path>] [`--deny-network`] <command>:
            Run an external command in an isolated build environment based on the `Brewfile` dependencies.

            This sanitised build environment ignores unrequested dependencies, which makes sure that things you didn't specify in your `Brewfile` won't get picked up by commands like `bundle install`, `npm install`, etc. It will also add compiler flags which will help with finding keg-only dependencies like `openssl`, `icu4c`, etc.
          EOS
          named_args :command
          switch "--install",
                 description: "Run `install` before executing the command."
          switch "--services",
                 description: "Temporarily start services while executing the command.",
                 env:         :bundle_services
          switch "--check",
                 description: "Check that all dependencies in the Brewfile are installed before " \
                              "executing the command.",
                 env:         :bundle_check
          switch "--no-secrets",
                 description: "Attempt to remove secrets from the environment before executing the command.",
                 env:         :bundle_no_secrets
          flag "--sandbox=",
               description: "Run <command> in Homebrew's sandbox, allowing writes to <path> and Homebrew's " \
                            "temporary and cache directories."
          switch "--deny-network",
                 description: "Deny network access from inside the sandbox.",
                 depends_on:  "--sandbox="
        end

        sig { override.void }
        def run
          self.class.run_command(*args.named, args:, context:)
        end

        sig { params(named_args: String, args: T.untyped, context: Homebrew::Cmd::Bundle::SubcommandContext).void }
        def self.run_command(*named_args, args:, context:)
          sandbox_path = args.sandbox
          sandbox_options = {}
          if sandbox_path
            sandbox_options[:sandbox_path] = sandbox_path
            sandbox_options[:deny_network] = args.deny_network?
          end

          run_external_command(
            *named_args,
            global:     context.global,
            file:       context.file,
            subcommand: context.subcommand,
            services:   args.services?,
            check:      args.check?,
            no_secrets: args.no_secrets?,
            **sandbox_options,
          )
        end

        extend Utils::Output::Mixin

        PATH_LIKE_ENV_REGEX = /.+#{File::PATH_SEPARATOR}/
      end

      require_relative "exec/execution"
      require_relative "exec/paths"
      require_relative "exec/services"
    end
  end
end
