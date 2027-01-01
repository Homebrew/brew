# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula_installer"
require "development_tools"
require "install"
require "install/fetch_result"
require "reinstall"
require "cask/utils"
require "cask/installer"
require "cask/reinstall"
require "upgrade"
require "api"
require "trust"

module Homebrew
  module Cmd
    class Reinstall < AbstractCommand
      cmd_args do
        description <<~EOS
          Uninstall and then reinstall a <formula> or <cask> using the same options it was
          originally installed with, plus any appended options specific to a <formula>.

          Homebrew upgrades outdated dependants and reinstalls those with broken library
          links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

          Homebrew runs `brew cleanup` for the reinstalled packages and, every
          `$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages.
          Set `HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

          In a terminal, Homebrew asks for confirmation if the plan includes
          dependencies or dependants. It skips the prompt in non-interactive sessions.
        EOS
        switch "-d", "--debug",
               description: "If brewing fails, open an interactive debugging session with access to IRB " \
                            "or a shell inside the temporary build directory."
        switch "--display-times",
               description: "Print install times for each package at the end of the run.",
               env:         :display_install_times
        switch "-f", "--force",
               description: "Install without checking for previously installed keg-only or " \
                            "non-migrated versions."
        switch "-v", "--verbose",
               description: "Print the verification and post-install steps."
        switch "--no-ask", "--yes", "-y",
               description: "Skip the confirmation prompt.",
               env:         :no_ask
        switch "--ask",
               description: "Ask for confirmation before proceeding.",
               env:         :ask,
               replacement: "the default behaviour",
               odisabled:   true
        [
          [:switch, "--formula", "--formulae", {
            description: "Treat all named arguments as formulae.",
          }],
          [:switch, "-s", "--build-from-source", {
            description: "Compile <formula> from source even if a bottle is available.",
          }],
          [:switch, "-i", "--interactive", {
            description: "Download and patch <formula>, then open a shell. This allows the user to " \
                         "run `./configure --help` and otherwise determine how to turn the software " \
                         "package into a Homebrew package. If <formula> has a `fetch` block, first " \
                         "open a shell with network access after it runs.",
          }],
          [:switch, "--force-bottle", {
            description: "Install from a bottle if it exists for the current or newest version of " \
                         "macOS, even if it would not normally be used for installation.",
          }],
          [:switch, "--keep-tmp", {
            description: "Retain the temporary files created during installation.",
          }],
          [:switch, "--debug-symbols", {
            depends_on:  "--build-from-source",
            description: "Generate debug symbols on build. Source will be retained in a cache directory.",
          }],
          [:switch, "-g", "--git", {
            description: "Create a Git repository, useful for creating patches to the software.",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--cask", args.last
        end
        formula_options
        [
          [:switch, "--cask", "--casks", {
            description: "Treat all named arguments as casks.",
          }],
          [:switch, "--[no-]binaries", {
            description: "Disable/enable linking of helper executables (default: enabled).",
            env:         :cask_opts_binaries,
          }],
          [:switch, "--require-sha", {
            description: "Require all casks to have a checksum.",
            env:         :cask_opts_require_sha,
          }],
          [:switch, "--adopt", {
            description: "Adopt existing artifacts in the destination that are identical to those being installed. " \
                         "Cannot be combined with `--force`.",
          }],
          [:switch, "--skip-cask-deps", {
            description: "Skip installing cask dependencies.",
          }],
          [:switch, "--zap", {
            description: "For use with `brew reinstall --cask`. Remove all files associated with a cask. " \
                         "*May remove files which are shared between applications.*",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--formula", args.last
        end
        cask_options

        conflicts "--build-from-source", "--force-bottle"
        conflicts "--ask", "--no-ask"
        conflicts "--force", "--adopt"

        named_args [:formula, :cask], min: 1
      end

      sig {
        params(casks: T::Array[Cask::Cask], fetched: T.nilable(Install::FetchResult))
          .returns(T::Array[Cask::Cask])
      }
      def reinstall_casks(casks, fetched)
        return [] if casks.empty?

        Cask::Reinstall.reinstall_casks(
          *casks,
          binaries:        args.binaries?,
          verbose:         args.verbose?,
          force:           args.force?,
          adopt:           args.adopt?,
          require_sha:     args.cask_require_sha?,
          skip_cask_deps:  args.skip_cask_deps?,
          zap:             args.zap?,
          skip_prefetch:   !fetched.nil?,
          download_queue:  nil,
          cask_installers: fetched&.cask_installers,
        )
      rescue => e
        ofail e
        []
      end

      sig { override.void }
      def run
        args = self.args
        force = args.force?
        verbose = args.verbose?
        ask = !args.no_ask?
        Homebrew::Trust.trust_fully_qualified_items!(args.named, type: args.only_formula_or_cask, ask:)

        formulae, casks, unavailable_errors = args.named.to_resolved_packages

        Install.check_build_flags(formulae) if args.build_from_source?

        casks.reject! { |cask| pinned?(cask) }

        reinstalled_formulae = T.let([], T::Array[Formula])

        Install.ask_casks casks, action: "reinstallation", skip_cask_deps: args.skip_cask_deps? if ask

        unless formulae.empty?
          Install.perform_preinstall_checks_once

          install_options = {
            flags:                      args.flags_only,
            force_bottle:               args.force_bottle?,
            build_from_source_formulae: args.build_from_source_formulae,
            interactive:                args.interactive?,
            keep_tmp:                   args.keep_tmp?,
            debug_symbols:              args.debug_symbols?,
            force:,
            debug:                      args.debug?,
            quiet:                      args.quiet?,
            verbose:,
          }
          reinstall_contexts = formulae.filter_map do |formula|
            next if pinned?(formula)

            Migrator.migrate_if_needed(formula, force:)
            Homebrew::Reinstall.build_install_context(
              formula.latest_formula,
              **install_options,
              git: args.git?,
            )
          end

          formulae_installers = reinstall_contexts.map(&:formula_installer)
          formulae_installers, shared_download_queue = Install.start_prelude_fetch(formulae_installers, skip: ask)

          dependants = begin
            Upgrade.dependants(formulae, **install_options, ask:)
          # Ensure the early download queue is shut down on interrupts.
          rescue Exception # rubocop:disable Lint/RescueException
            shared_download_queue&.shutdown
            raise
          end

          # Main block: if asking the user is enabled, show dry-run information.
          Install.ask_formulae(formulae_installers, dependants, action: "reinstallation", **install_options) if ask
          dependent_formulae_installers = Upgrade.dependent_formula_installers(dependants, formulae,
                                                                               **install_options)

          download_queue = shared_download_queue || Homebrew::DownloadQueue.new(pour: true)
          fetched = Install::FetchResult.fetch(formulae_installers, dependent_formulae_installers, casks,
                                               download_queue:) do |cask|
            Cask::Installer.new(
              cask,
              binaries:       args.binaries?,
              verbose:,
              force:,
              adopt:          args.adopt?,
              skip_cask_deps: args.skip_cask_deps?,
              require_sha:    args.cask_require_sha?,
              reinstall:      true,
              zap:            args.zap?,
              download_queue:,
              defer_fetch:    true,
            )
          end
          formulae_installers = fetched.formula_installers
          dependent_formulae_installers = fetched.dependent_formula_installers

          Utils::Analytics.report_installs(formulae: formulae_installers | dependent_formulae_installers,
                                           casks:    fetched.cask_installers)

          # Reinstall everything that did download, rather than aborting the
          # whole run; the failures above still exit nonzero at the end.
          reinstalled_formulae = reinstall_fetched_formulae(reinstall_contexts, formulae_installers)

          reinstalled_formulae |= Upgrade.upgrade_dependents(
            dependants, formulae,
            **install_options,
            cleanup:                       false,
            prefetched_formula_installers: dependent_formulae_installers
          )
        end

        reinstalled_casks = reinstall_casks(casks, fetched)

        unavailable_errors.each { |e| ofail e }

        Install.finish_installation(
          formulae:      reinstalled_formulae,
          casks:         reinstalled_casks,
          display_times: args.display_times?,
        )
      end

      private

      sig {
        params(reinstall_contexts:  T::Array[Homebrew::Reinstall::InstallationContext],
               formulae_installers: T::Array[FormulaInstaller])
          .returns(T::Array[Formula])
      }
      def reinstall_fetched_formulae(reinstall_contexts, formulae_installers)
        reinstall_contexts.filter_map do |reinstall_context|
          next unless formulae_installers.include?(reinstall_context.formula_installer)

          Homebrew::Reinstall.reinstall_formula(reinstall_context)
          reinstall_context.formula
        rescue BuildError
          # Reported (with analytics) by the global handler in `brew.rb`.
          raise
        rescue => e
          ofail "#{reinstall_context.formula.full_specified_name}: #{e}"
          nil
        end
      end

      sig { params(package: T.any(Formula, Cask::Cask)).returns(T::Boolean) }
      def pinned?(package)
        return false unless package.pinned?

        ofail "#{package.full_name} is pinned. You must unpin it to reinstall."
        true
      end
    end
  end
end
