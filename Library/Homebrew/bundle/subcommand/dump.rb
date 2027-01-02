# typed: strict
# frozen_string_literal: true

require "abstract_subcommand"
require "bundle/extensions/extension"

require "bundle/dumper"
module Homebrew
  module Cmd
    class Bundle < Homebrew::AbstractCommand
      class DumpSubcommand < Homebrew::AbstractSubcommand
        Context = type_member { { fixed: SubcommandContext } }
        Targets = type_member { { fixed: NilClass } }

        subcommand_args do
          extensions = Homebrew::Bundle.extensions
          usage_banner <<~EOS
            `brew bundle dump`:
            Write all installed casks/formulae/images/taps into a `Brewfile` in the current directory or to a custom file specified with the `--file` option. This is useful as an installed-state snapshot and can be kept in version control and diffed.
          EOS
          named_args :none
          switch "--install", description: "Run `install` before dumping dependencies."
          switch "-f", "--force", description: "Overwrite an existing `Brewfile`."
          SubcommandContext.add_core_type_switches(self, "dump")
          switch "--adoptable", env:         :bundle_dump_adoptable,
                                description: "Include casks for unmanaged macOS apps found by `brew adoptable-casks`."
          switch "--no-adoptable", description: "Exclude casks listed by `brew adoptable-casks`."
          conflicts "--adoptable", "--no-adoptable"
          extensions.select(&:dump_supported?).each do |extension|
            switch "--#{extension.flag}", description: extension.switch_description("Dump #{extension.banner_name}.")
          end
          extensions.select(&:dump_disable_supported?).each do |extension|
            env = "HOMEBREW_#{extension.dump_disable_env.to_s.upcase}"
            switch "--no-#{extension.flag}",
                   description: "#{extension.dump_disable_description} " \
                                "Enabled by default if `$#{env}` is set."
            switch "--no-dump-#{extension.flag}",
                   description: extension.dump_disable_description,
                   env:         extension.dump_disable_env
          end
          switch "--no-describe",
                 description: "Do not add description comments above each line. Description comments are " \
                              "the default.",
                 env:         :bundle_no_describe
          switch "--describe",
                 description: "Add a description comment above each line, unless the " \
                              "dependency does not have a description. This is the default unless " \
                              "`$HOMEBREW_BUNDLE_NO_DESCRIBE` is set.",
                 env:         :bundle_describe,
                 replacement: "the default behaviour",
                 odisabled:   true
          conflicts "--describe", "--no-describe"
          switch "--no-restart", description: "Do not add `restart_service` to formula lines."
        end

        sig { override.void }
        def run
          core_type_options = context.core_type_options(args, "dump")
          Homebrew::Bundle::Dumper.dump_brewfile(
            global:          context.global,
            file:            context.file,
            describe:        !args.no_describe?,
            force:           context.force,
            no_restart:      args.no_restart?,
            taps:            core_type_options.fetch(:taps),
            formulae:        core_type_options.fetch(:formulae),
            casks:           core_type_options.fetch(:casks),
            adoptable:       args.adoptable?,
            extension_types: context.extensions.select(&:dump_supported?).to_h do |extension|
              disabled = extension.dump_disable_supported? &&
                         context.extension_dump_disabled?(args, extension)
              enabled = !disabled &&
                        (context.extension_selected?(args, extension) || context.no_type_args)
              [extension.type, enabled]
            end,
          )
        end
      end
    end
  end
end
