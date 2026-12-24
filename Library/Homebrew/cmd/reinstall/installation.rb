# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Reinstall
      sig { override.void }
      def run
        args = self.args
        force = args.force?
        verbose = args.verbose?
        ask = !args.no_ask?
        Homebrew::Trust.trust_fully_qualified_items!(args.named, type: args.only_formula_or_cask, ask:)

        formulae, casks, unavailable_errors = args.named.to_resolved_packages

        if args.build_from_source?
          unless DevelopmentTools.installed?
            raise BuildFlagsError.new(["--build-from-source"], bottled: formulae.all?(&:bottled?))
          end

          Install.warn_on_build_from_source
        end

        casks.reject! do |cask|
          next false unless cask.pinned?

          ofail "#{cask.full_name} is pinned. You must unpin it to reinstall."
          true
        end

        shared_download_queue = T.let(nil, T.nilable(Homebrew::DownloadQueue))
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
            if formula.pinned?
              ofail "#{formula.full_name} is pinned. You must unpin it to reinstall."
              next
            end
            Migrator.migrate_if_needed(formula, force:)
            Homebrew::Reinstall.build_install_context(
              formula.latest_formula,
              **install_options,
              git: args.git?,
            )
          end

          formulae_installers = reinstall_contexts.map(&:formula_installer)
          if !ask && formulae_installers.any?
            download_queue = Homebrew::DownloadQueue.new(pour: true)
            shared_download_queue = download_queue
            formulae_installers = Install.prelude_fetch_formulae(formulae_installers, download_queue:)
          end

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
          reinstall_contexts.each do |reinstall_context|
            next unless formulae_installers.include?(reinstall_context.formula_installer)

            Homebrew::Reinstall.reinstall_formula(reinstall_context)
            reinstalled_formulae << reinstall_context.formula
          rescue BuildError
            # Reported (with analytics) by the global handler in `brew.rb`.
            raise
          rescue => e
            ofail "#{reinstall_context.formula.full_specified_name}: #{e}"
          end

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
    end
  end
end
