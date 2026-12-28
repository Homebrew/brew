# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig {
        params(
          formulae:             T::Array[Formula],
          prefetch_only:        T::Boolean,
          use_prefetched:       T::Boolean,
          dry_run:              T::Boolean,
          download_queue:       T.nilable(Homebrew::DownloadQueue),
          prefetch_names:       T.nilable(T::Array[String]),
          prefetch_upgrades:    T.nilable(T::Array[VersionChange]),
          show_upgrade_summary: T::Boolean,
        ).returns(T::Boolean)
      }
      def upgrade_outdated_formulae!(formulae, prefetch_only: false, use_prefetched: false,
                                     dry_run: args.dry_run?,
                                     download_queue: nil,
                                     prefetch_names: nil,
                                     prefetch_upgrades: nil,
                                     show_upgrade_summary: true)
        return false if args.cask?

        use_prefetched_context = use_prefetched && @prefetched_formulae_upgrade_context
        context = if use_prefetched_context
          @prefetched_formulae_upgrade_context
        else
          formulae_upgrade_context(formulae, show_upgrade_summary:, dry_run:)
        end
        if context.blank?
          if prefetch_only
            @prefetched_formulae_upgrade_context = FormulaeUpgradeContext.new(
              formulae_to_install: [],
              formulae_installer:  [],
              dependants:          Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []),
            )
            return true
          end
          return false
        end

        if prefetch_only
          prefetch_download_queue = download_queue || Homebrew::DownloadQueue.default
          dependent_formulae_installer = Upgrade.dependent_formula_installers(
            context.dependants,
            context.formulae_installer.map(&:formula),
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
          valid_formula_installers = Install.enqueue_formulae((context.formulae_installer +
                                                               dependent_formulae_installer)
                                                                .uniq { |fi| fi.formula.full_name },
                                                              download_queue: prefetch_download_queue)
          prefetch_names&.replace(valid_formula_installers.map { |fi| fi.formula.name })
          prefetch_upgrades&.replace(formula_version_changes(valid_formula_installers.map(&:formula)))
          valid_dependent_formulae_installer = valid_formula_installers & dependent_formulae_installer
          @prefetched_formulae_upgrade_context = FormulaeUpgradeContext.new(
            formulae_to_install:          context.formulae_to_install,
            formulae_installer:           valid_formula_installers & context.formulae_installer,
            dependants:                   Upgrade::Dependents.new(
              upgradeable: valid_dependent_formulae_installer.map(&:formula),
              pinned:      context.dependants.pinned,
              skipped:     context.dependants.skipped,
            ),
            pinned_formulae:              context.pinned_formulae,
            dependent_formulae_installer: valid_dependent_formulae_installer,
          )
          return true
        end

        planned_formula_version_changes = formula_version_changes(context.formulae_installer.map(&:formula),
                                                                  include_sizes: dry_run)
        dependent_formulae = context.dependants.upgradeable.dup
        planned_dependent_version_changes = formula_version_changes(dependent_formulae, include_sizes: dry_run)
        skip_formula_names = if dry_run
          (context.formulae_installer.map(&:formula) + context.dependants.upgradeable)
            .uniq(&:full_name)
            .map(&:full_name)
        else
          []
        end

        upgraded_formula_installers = Upgrade.upgrade_formulae(
          context.formulae_installer,
          dry_run:,
          verbose:            args.verbose?,
          fetch:              !use_prefetched_context,
          cleanup:            false,
          skip_formula_names:,
          dependency_summary: final_upgrade_summary.dependencies,
        )

        prefetched_dependent_formulae_installer = if use_prefetched_context
          context.dependent_formulae_installer
        end
        upgraded_dependent_formulae = Upgrade.upgrade_dependents(
          context.dependants, context.formulae_to_install,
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
          show_pinned_summary:           false,
          prefetched_formula_installers: prefetched_dependent_formulae_installer,
          skip_formula_names:
        )

        if dry_run
          record_formula_upgrade_summary(context,
                                         formulae_installer:        upgraded_formula_installers,
                                         version_changes:           planned_formula_version_changes,
                                         dependent_version_changes: planned_dependent_version_changes)
          if !args.no_ask? && args.named.present? &&
             Install.formulae_ask_prompt_needed?(upgraded_formula_installers, context.dependants)
            @ask_prompt_required = true
          end
        else
          @upgraded_formulae.concat(upgraded_formula_installers.map(&:formula) + upgraded_dependent_formulae)
                            .uniq!(&:full_name)
          upgraded_formulae_by_identity = T.let({}.compare_by_identity, T::Hash[Formula, T::Boolean])
          (upgraded_formula_installers.map(&:formula) + upgraded_dependent_formulae).each do |formula|
            upgraded_formulae_by_identity[formula] = true
          end
          formula_version_changes =
            context.formulae_installer.map(&:formula).each_with_index.filter_map do |formula, index|
              planned_formula_version_changes.fetch(index) if upgraded_formulae_by_identity.key?(formula)
            end
          dependent_version_changes = dependent_formulae.each_with_index.filter_map do |formula, index|
            planned_dependent_version_changes.fetch(index) if upgraded_formulae_by_identity.key?(formula)
          end
          record_formula_upgrade_summary(
            context,
            formulae_installer:        upgraded_formula_installers,
            version_changes:           formula_version_changes,
            dependent_version_changes:,
          )
        end

        @prefetched_formulae_upgrade_context = nil if use_prefetched_context
        true
      end
    end
  end
end
