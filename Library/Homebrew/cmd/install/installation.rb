# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class InstallCmd
      sig { params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask], ask: T::Boolean).void }
      def install_packages(formulae, casks, ask:)
        args = self.args
        dry_run = args.dry_run?
        installed_on_request = !args.as_dependency?
        cask_upgrade_summary = T.let([], T::Array[VersionChange])

        installed_casks, new_casks, upgrade_casks, fetch_casks = plan_cask_installation(casks)
        # Only a mixed invocation has formulae left to report. The formula
        # path below runs preinstall checks that are not dry-run guarded.
        return if dry_run && casks.any? && formulae.empty?

        failed_casks = T.let([], T::Array[Cask::Cask])
        prefetched_cask_installers = []
        check_build_flags(formulae)

        installed_formulae = formulae.select do |f|
          Install.install_formula?(
            f,
            head:                 args.HEAD?,
            fetch_head:           args.fetch_HEAD?,
            only_dependencies:    args.only_dependencies?,
            force:                args.force?,
            quiet:                args.quiet?,
            skip_link:            args.skip_link?,
            overwrite:            args.overwrite?,
            installed_on_request:,
            dry_run:,
          )
        end

        return if formulae.any? && installed_formulae.empty? && casks.empty?

        require "install"
        require "install/fetch_result"
        initial_package_count = Homebrew.messages.package_count

        formulae_installer = Install.formula_installers(
          installed_formulae,
          installed_on_request:,
          build_bottle:               args.build_bottle?,
          force_bottle:               args.force_bottle?,
          bottle_arch:                args.bottle_arch,
          ignore_deps:                args.ignore_dependencies?,
          only_deps:                  args.only_dependencies?,
          include_test_formulae:      args.include_test_formulae,
          build_from_source_formulae: args.build_from_source_formulae,
          cc:                         args.cc,
          git:                        args.git?,
          interactive:                args.interactive?,
          keep_tmp:                   args.keep_tmp?,
          debug_symbols:              args.debug_symbols?,
          force:                      args.force?,
          overwrite:                  args.overwrite?,
          debug:                      args.debug?,
          quiet:                      args.quiet?,
          verbose:                    args.verbose?,
          dry_run:,
          skip_post_install:          args.skip_post_install?,
          skip_link:                  args.skip_link?,
        )

        shared_download_queue = T.let(nil, T.nilable(Homebrew::DownloadQueue))
        if !dry_run && formulae_installer.any?
          shared_download_queue = Homebrew::DownloadQueue.new(pour: true)
          # Start bottle manifest (and, once downloads are confirmed, bottle)
          # transfers before the local-only work below.
          formulae_installer = Install.prelude_fetch_formulae(formulae_installer,
                                                              download_queue: shared_download_queue,
                                                              metadata_only:  ask)
        end

        begin
          Install.perform_preinstall_checks_once
          Install.check_cc_argv(args.cc)

          dependants = Upgrade.dependants(
            installed_formulae,
            flags:                      args.flags_only,
            ask:                        ask,
            installed_on_request:,
            force_bottle:               args.force_bottle?,
            build_from_source_formulae: args.build_from_source_formulae,
            interactive:                args.interactive?,
            keep_tmp:                   args.keep_tmp?,
            debug_symbols:              args.debug_symbols?,
            force:                      args.force?,
            debug:                      args.debug?,
            quiet:                      args.quiet?,
            verbose:                    args.verbose?,
            dry_run:,
          )

          # Main block: if asking the user is enabled, show dry-run information.
          if ask
            shared_download_queue&.fetch(only: Resource::BottleManifest,
                                         heading: "Downloading bottle manifests", allow_failures: true)
            Install.ask_formulae(
              formulae_installer,
              dependants,
              flags:                      args.flags_only,
              force_bottle:               args.force_bottle?,
              build_from_source_formulae: args.build_from_source_formulae,
              interactive:                args.interactive?,
              keep_tmp:                   args.keep_tmp?,
              debug_symbols:              args.debug_symbols?,
              force:                      args.force?,
              debug:                      args.debug?,
              quiet:                      args.quiet?,
              verbose:                    args.verbose?,
            )
          end
        # Ensure the early download queue is shut down on interrupts and declined prompts.
        rescue Exception # rubocop:disable Lint/RescueException
          shared_download_queue&.shutdown
          raise
        end

        dependent_formulae_installer = if dry_run
          []
        else
          Upgrade.dependent_formula_installers(
            dependants,
            installed_formulae,
            flags:                      args.flags_only,
            force_bottle:               args.force_bottle?,
            build_from_source_formulae: args.build_from_source_formulae,
            interactive:                args.interactive?,
            keep_tmp:                   args.keep_tmp?,
            debug_symbols:              args.debug_symbols?,
            force:                      args.force?,
            debug:                      args.debug?,
            quiet:                      args.quiet?,
            verbose:                    args.verbose?,
          )
        end

        if !dry_run && (formulae_installer.any? || dependent_formulae_installer.any? || fetch_casks.any?)
          download_queue = shared_download_queue || Homebrew::DownloadQueue.new(pour: true)
          shared_download_queue = nil
          fetched = fetch_installers(formulae_installer, dependent_formulae_installer, fetch_casks,
                                     upgrade_casks, failed_casks, download_queue:, installed_on_request:,
                                     prefetched_cask_installers:)
          formulae_installer = fetched.formula_installers
          dependent_formulae_installer = fetched.dependent_formula_installers
          prefetched_cask_installers = fetched.cask_installers
          Utils::Analytics.report_installs(formulae: formulae_installer + dependent_formulae_installer,
                                           casks:    prefetched_cask_installers)
        end
        shared_download_queue&.shutdown

        installed_or_upgraded_formulae = Install.install_formulae(
          formulae_installer,
          dry_run:,
          verbose: args.verbose?,
          cleanup: false,
        )

        installed_or_upgraded_formulae |= Upgrade.upgrade_dependents(
          dependants, installed_formulae,
          flags:                         args.flags_only,
          dry_run:,
          force_bottle:                  args.force_bottle?,
          build_from_source_formulae:    args.build_from_source_formulae,
          interactive:                   args.interactive?,
          keep_tmp:                      args.keep_tmp?,
          debug_symbols:                 args.debug_symbols?,
          force:                         args.force?,
          debug:                         args.debug?,
          quiet:                         args.quiet?,
          verbose:                       args.verbose?,
          cleanup:                       false,
          prefetched_formula_installers: dependent_formulae_installer
        )

        Install.finish_installation(
          formulae:      installed_or_upgraded_formulae,
          casks:         install_casks(new_casks, installed_casks, failed_casks,
                                       prefetched_cask_installers, cask_upgrade_summary, installed_on_request:),
          dry_run:,
          display_times: args.display_times?,
        )
        return if cask_upgrade_summary.blank? || Homebrew.messages.package_count - initial_package_count < 2

        Cask::Upgrade.show_upgrade_summary(cask_upgrade_summary, verb: "Upgraded")
      end
    end
  end
end
