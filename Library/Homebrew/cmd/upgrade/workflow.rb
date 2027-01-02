# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig { override.void }
      def run
        @prefetched_formulae_upgrade_context = T.let(nil, T.nilable(FormulaeUpgradeContext))
        prefetched_cask_upgrade_casks = T.let([], T::Array[Cask::Cask])
        prefetched_cask_installers = T.let([], T::Array[Cask::Installer])
        prefetched_cask_errors = T.let([], T::Array[StandardError])
        @final_upgrade_summary = T.let(FinalUpgradeSummary.new, T.nilable(FinalUpgradeSummary))
        @ask_prompt_required = false
        @upgraded_formulae.clear
        @upgraded_casks.clear
        @displayed_upgrade_summary_sections.clear
        @initial_package_count = Homebrew.messages.package_count
        dry_run = args.dry_run?
        ask = !args.no_ask? && !dry_run

        named = args.named.presence
        formulae, casks, unavailable_errors = upgrade_targets(ask:)
        return if args.vulnerable? && formulae.empty?

        # If one or more formulae are specified, but no casks were
        # specified, we want to make note of that so we don't
        # try to upgrade all outdated casks.
        #
        # When names were given, we must also prevent empty resolved lists
        # from triggering the "upgrade all" path (which happens when all
        # names failed resolution).
        if named || args.vulnerable?
          formulae = formulae.presence
          casks = casks.presence
        end

        formulae_prefetched = T.let(false, T::Boolean)
        prefetched_casks = T.let(false, T::Boolean)
        formulae, casks, planned_fetch_names, upgrade_planned = preview_upgrade_targets(formulae, casks, ask:)

        if !dry_run && upgrade_planned
          formulae_prefetched, prefetched_casks = prefetch_upgrades(
            formulae, casks, planned_fetch_names, prefetched_cask_upgrade_casks:, prefetched_cask_installers:,
            prefetched_cask_errors:
          )
        end

        if formulae
          upgrade_outdated_formulae!(
            formulae,
            use_prefetched:       formulae_prefetched,
            show_upgrade_summary: false,
          )
        end
        if prefetched_casks
          upgrade_outdated_casks!(
            prefetched_cask_upgrade_casks,
            skip_prefetch:              true,
            show_upgrade_summary:       false,
            download_queue:             nil,
            prefetched_cask_errors:     prefetched_cask_errors,
            prefetched_cask_installers:,
          )
        elsif casks
          upgrade_outdated_casks!(
            casks,
            skip_prefetch:        false,
            show_upgrade_summary: false,
            download_queue:       nil,
          )
        end

        finish_upgrade(unavailable_errors, dry_run:)
      rescue Homebrew::UntrustedTapError => e
        raise if !dry_run || named.nil?

        Homebrew::Trust.print_incomplete_plan(named)
        ofail e.message
      end

      private

      sig {
        params(formulae: T.nilable(T::Array[Formula]), casks: T.nilable(T::Array[Cask::Cask]), ask: T::Boolean)
          .returns([T.nilable(T::Array[Formula]), T.nilable(T::Array[Cask::Cask]), T::Array[String], T::Boolean])
      }
      def preview_upgrade_targets(formulae, casks, ask:)
        return [formulae, casks, [], true] unless ask

        planned_fetch_names = preview_upgrades(formulae, casks)
        upgrade_planned = final_upgrade_summary.all_version_changes.present?
        return [nil, nil, planned_fetch_names, false] if Homebrew.failed? && !upgrade_planned

        @final_upgrade_summary = FinalUpgradeSummary.new
        [formulae, casks, planned_fetch_names, upgrade_planned]
      end

      sig { params(unavailable_errors: T::Array[StandardError], dry_run: T::Boolean).void }
      def finish_upgrade(unavailable_errors, dry_run:)
        unavailable_errors.each { |e| ofail e }

        Homebrew::Reinstall.reinstall_pkgconf_if_needed!(dry_run:)

        Install.finish_installation(
          formulae:      @upgraded_formulae,
          casks:         @upgraded_casks,
          dry_run:,
          display_times: args.display_times?,
        )

        show_final_upgrade_summary
      end

      sig {
        params(formulae: T.nilable(T::Array[Formula]), casks: T.nilable(T::Array[Cask::Cask]),
               planned_fetch_names: T::Array[String], prefetched_cask_upgrade_casks: T::Array[Cask::Cask],
               prefetched_cask_installers: T::Array[Cask::Installer], prefetched_cask_errors: T::Array[StandardError])
          .returns([T::Boolean, T::Boolean])
      }
      def prefetch_upgrades(formulae, casks, planned_fetch_names, prefetched_cask_upgrade_casks:,
                            prefetched_cask_installers:, prefetched_cask_errors:)
        return [false, false] if formulae.nil? && casks.nil?

        prefetched_formulae_names = T.let([], T::Array[String])
        prefetched_cask_names = T.let([], T::Array[String])
        formulae_prefetched = T.let(false, T::Boolean)
        prefetched_casks = T.let(false, T::Boolean)
        shared_download_queue = Homebrew::DownloadQueue.new(pour: true)
        # The preview before the prompt already knows what will be
        # upgraded, so print the heading before the prefetch works it out again.
        early_fetch_heading = Install.combined_fetch_downloads_heading(formula_names: planned_fetch_names)
        shared_download_queue.print_heading(early_fetch_heading) if early_fetch_heading
        begin
          if formulae
            formulae_prefetched = upgrade_outdated_formulae!(
              formulae,
              prefetch_only:        true,
              download_queue:       shared_download_queue,
              prefetch_names:       prefetched_formulae_names,
              prefetch_upgrades:    [],
              show_upgrade_summary: false,
            )
          end
          if casks
            prefetched_casks = prefetch_outdated_casks!(
              casks,
              download_queue:      shared_download_queue,
              prefetch_names:      prefetched_cask_names,
              prefetch_upgrades:   [],
              prefetch_casks:      prefetched_cask_upgrade_casks,
              prefetch_installers: prefetched_cask_installers,
              prefetch_errors:     prefetched_cask_errors,
            )
          end
          unless early_fetch_heading
            fetch_heading = Install.combined_fetch_downloads_heading(
              formula_names: prefetched_formulae_names,
              cask_names:    prefetched_cask_names,
            ) || "Fetching dependency downloads"
          end
          shared_download_queue.fetch(heading: fetch_heading)
          # Only redo the slower unprefetched fetch for the kind of package
          # that actually failed, so e.g. one bad bottle does not also
          # re-verify every already downloaded cask. The unprefetched fetch
          # must fetch failed formulae again from scratch, so they cannot
          # stay marked as already fetched.
          failed_cask_downloads, failed_formula_downloads =
            shared_download_queue.failed_downloads.partition { |download| download.is_a?(Cask::Download) }
          Install.unmark_failed_formulae(failed_formula_downloads)
          formulae_prefetched = false if failed_formula_downloads.any?
          prefetched_casks = false if failed_cask_downloads.any?
          if prefetched_casks
            Install.fetch_cask_dependencies(prefetched_cask_installers, download_queue: shared_download_queue)
          end
          context = @prefetched_formulae_upgrade_context if formulae_prefetched
          Utils::Analytics.report_installs(
            formulae: [*context&.formulae_installer, *context&.dependent_formulae_installer],
            casks:    prefetched_casks ? prefetched_cask_installers : [],
          )
          [formulae_prefetched, prefetched_casks]
        ensure
          shared_download_queue.shutdown
        end
      end
    end
  end
end
