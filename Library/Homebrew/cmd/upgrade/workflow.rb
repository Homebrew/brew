# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig { override.void }
      def run
        @prefetched_formulae_upgrade_context = T.let(nil, T.nilable(FormulaeUpgradeContext))
        prefetched_formulae_names = T.let([], T::Array[String])
        prefetched_cask_names = T.let([], T::Array[String])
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
        skip_upgrades_after_failed_ask_preview = T.let(false, T::Boolean)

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
        only_upgrade_formulae = (named || formulae.present?) && casks.blank?
        only_upgrade_casks = (named || casks.present?) && formulae.blank?

        formulae_prefetched = T.let(false, T::Boolean)
        prefetched_casks = T.let(false, T::Boolean)
        ask_upgrade_planned = T.let(false, T::Boolean)
        planned_fetch_names = T.let([], T::Array[String])
        if ask
          planned_fetch_names = preview_upgrades(only_upgrade_casks ? nil : formulae,
                                                 only_upgrade_formulae ? nil : casks)
          ask_upgrade_planned = final_upgrade_summary.all_version_changes.present?
          skip_upgrades_after_failed_ask_preview = Homebrew.failed? && !ask_upgrade_planned
          @final_upgrade_summary = FinalUpgradeSummary.new unless skip_upgrades_after_failed_ask_preview
        end

        if !dry_run && (!ask || ask_upgrade_planned) && !(only_upgrade_formulae && only_upgrade_casks)
          shared_download_queue = Homebrew::DownloadQueue.new(pour: true)
          # The preview before the prompt already knows what will be
          # upgraded, so print the heading before the prefetch works it out again.
          early_fetch_heading = Install.combined_fetch_downloads_heading(formula_names: planned_fetch_names)
          shared_download_queue.print_heading(early_fetch_heading) if early_fetch_heading
          begin
            unless only_upgrade_casks
              formulae_prefetched = upgrade_outdated_formulae!(
                formulae,
                prefetch_only:        true,
                download_queue:       shared_download_queue,
                prefetch_names:       prefetched_formulae_names,
                prefetch_upgrades:    [],
                show_upgrade_summary: false,
              )
            end
            unless only_upgrade_formulae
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
            formulae_prefetched, prefetched_casks = finish_prefetch(
              shared_download_queue, prefetched_cask_installers, formulae_prefetched:, prefetched_casks:
            )
          ensure
            shared_download_queue.shutdown
          end
        end

        if !only_upgrade_casks && !skip_upgrades_after_failed_ask_preview
          upgrade_outdated_formulae!(
            formulae,
            use_prefetched:       formulae_prefetched,
            show_upgrade_summary: false,
          )
        end
        if !only_upgrade_formulae && !skip_upgrades_after_failed_ask_preview
          if prefetched_casks
            upgrade_outdated_casks!(
              prefetched_cask_upgrade_casks,
              skip_prefetch:              true,
              show_upgrade_summary:       false,
              download_queue:             nil,
              prefetched_cask_errors:     prefetched_cask_errors,
              prefetched_cask_installers:,
            )
          else
            upgrade_outdated_casks!(
              casks,
              skip_prefetch:        false,
              show_upgrade_summary: false,
              download_queue:       nil,
            )
          end
        end

        unavailable_errors.each { |e| ofail e }

        Homebrew::Reinstall.reinstall_pkgconf_if_needed!(dry_run:)

        Install.finish_installation(
          formulae:      @upgraded_formulae,
          casks:         @upgraded_casks,
          dry_run:,
          display_times: args.display_times?,
        )

        show_final_upgrade_summary
      rescue Homebrew::UntrustedTapError => e
        raise if !dry_run || named.nil?

        Homebrew::Trust.print_incomplete_plan(named)
        ofail e.message
      end

      private

      sig {
        params(
          shared_download_queue: Homebrew::DownloadQueue, prefetched_cask_installers: T::Array[Cask::Installer],
          formulae_prefetched: T::Boolean, prefetched_casks: T::Boolean
        ).returns([T::Boolean, T::Boolean])
      }
      def finish_prefetch(shared_download_queue, prefetched_cask_installers, formulae_prefetched:, prefetched_casks:)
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
      end
    end
  end
end
