# typed: strict
# frozen_string_literal: true

module Homebrew
  module Upgrade
    sig {
      params(deps: Dependents, formulae: T::Array[Formula], flags: T::Array[String],
             dry_run: T::Boolean, installed_on_request: T::Boolean, force_bottle: T::Boolean,
             build_from_source_formulae: T::Array[String], interactive: T::Boolean, keep_tmp: T::Boolean,
             debug_symbols: T::Boolean, force: T::Boolean, debug: T::Boolean, quiet: T::Boolean,
             verbose: T::Boolean, skip_formula_names: T::Array[String], cleanup: T::Boolean,
             show_pinned_summary: T::Boolean,
             prefetched_formula_installers: T.nilable(T::Array[FormulaInstaller]),
             planned_version_changes: T::Array[VersionChange],
             dependency_summary: T.nilable(Install::DependencySummary)).returns(T::Array[Formula])
    }
    def self.upgrade_dependents(deps, formulae, flags:, dry_run: false, installed_on_request: false,
                                force_bottle: false, build_from_source_formulae: [], interactive: false,
                                keep_tmp: false, debug_symbols: false, force: false, debug: false, quiet: false,
                                verbose: false, skip_formula_names: [], cleanup: true, show_pinned_summary: true,
                                prefetched_formula_installers: nil, planned_version_changes: [],
                                dependency_summary: nil)
      return [] if deps.blank?

      report_skipped_dependents(deps, show_pinned_summary:)

      upgradeable, upgraded_formulae = partition_dependents(deps, formulae, skip_formula_names, dry_run:)

      return upgraded_formulae if upgradeable.blank?

      dependent_installers = T.let([], T::Array[FormulaInstaller])
      unless dry_run
        dependent_installers = if prefetched_formula_installers
          prefetched_dependents(prefetched_formula_installers, upgradeable)
        else
          formula_installers(upgradeable.dup, flags:, force_bottle:, build_from_source_formulae:, dependents: true,
                             interactive:, keep_tmp:, debug_symbols:, force:, debug:, quiet:, verbose:)
        end
        upgradeable = dependent_installers.map(&:formula)
      end

      report_upgradeable_dependents(upgradeable, formulae, dry_run:, planned_version_changes:)

      if dependent_installers.present?
        upgraded = upgrade_formulae(dependent_installers, verbose:, cleanup:, skip_formula_names:,
                                    dependency_summary:, fetch: prefetched_formula_installers.nil?)
        upgraded_formulae.concat(upgraded.map(&:formula))
      end

      reinstallable_broken_dependents = check_broken_dependents(dry_run:)
      return upgraded_formulae if dry_run || reinstallable_broken_dependents.nil?

      reinstall_contexts = reinstallable_broken_dependents.map do |formula|
        Reinstall.build_install_context(
          formula, flags:, force_bottle:,
          build_from_source_formulae: build_from_source_formulae + [formula.full_name],
          interactive:, keep_tmp:, debug_symbols:, force:, debug:, quiet:, verbose:
        )
      end

      reinstall_broken_dependents(reinstall_contexts, verbose:)
      upgraded_formulae
    end

    sig {
      params(deps: Dependents, formulae: T::Array[Formula], skip_formula_names: T::Array[String],
             dry_run: T::Boolean)
        .returns([T::Array[Formula], T::Array[Formula]])
    }
    private_class_method def self.partition_dependents(deps, formulae, skip_formula_names, dry_run:)
      installed_formulae = FormulaInstaller.installed
      installed, upgradeable = deps.upgradeable.partition { |f| installed_formulae.include?(f) }
      upgraded_formulae = T.let([], T::Array[Formula])
      if dry_run
        upgradeable.reject! { |f| skip_formula_names.include?(f.full_name) }
      else
        primary_formula_names = formulae.map(&:full_name)
        upgraded_formulae = installed.reject { |f| primary_formula_names.include?(f.full_name) }
      end
      [upgradeable, upgraded_formulae]
    end

    sig {
      params(installers: T::Array[FormulaInstaller], upgradeable: T::Array[Formula]).returns(T::Array[FormulaInstaller])
    }
    private_class_method def self.prefetched_dependents(installers, upgradeable)
      upgradeable_names = upgradeable.map(&:full_name)
      filter_dependent_formula_installers(
        installers.select { |fi| upgradeable_names.include?(fi.formula.full_name) },
      )
    end

    sig {
      params(upgradeable: T::Array[Formula], formulae: T::Array[Formula], dry_run: T::Boolean,
             planned_version_changes: T::Array[VersionChange]).void
    }
    def self.report_upgradeable_dependents(upgradeable, formulae, dry_run:, planned_version_changes:)
      return if upgradeable.empty?

      installed_formulae = dry_run ? formulae : FormulaInstaller.installed
      formula_plural = Utils.pluralize("formula", installed_formulae.count)
      upgrade_verb = dry_run ? "Would upgrade" : "Upgrading"
      dependent_count = Utils.pluralize("dependent", upgradeable.count,
                                        include_count: true)
      ohai "#{upgrade_verb} #{dependent_count} of upgraded #{formula_plural}:"
      puts_no_installed_dependents_check_disable_message_if_not_already!
      puts Formatter.version_changes(upgradeable.map { |f| formula_version_change(f) },
                                     aligned_with: planned_version_changes).join("\n")
    end
    private_class_method :report_upgradeable_dependents

    sig { params(reinstall_contexts: T::Array[Reinstall::InstallationContext], verbose: T::Boolean).void }
    def self.reinstall_broken_dependents(reinstall_contexts, verbose:)
      valid_formula_installers = Install.fetch_formulae(reinstall_contexts.map(&:formula_installer))

      reinstall_contexts.each do |reinstall_context|
        next unless valid_formula_installers.include?(reinstall_context.formula_installer)

        Reinstall.reinstall_formula(reinstall_context)
      rescue FormulaInstallationAlreadyAttemptedError
        # We already attempted to reinstall f as part of the dependency tree of
        # another formula. In that case, don't generate an error, just move on.
        nil
      rescue BuildError => e
        e.dump(verbose:)
        puts
        Homebrew.failed = true
      rescue => e
        ofail e
      end
    end
    private_class_method :reinstall_broken_dependents

    sig { params(deps: Dependents, show_pinned_summary: T::Boolean).void }
    def self.report_skipped_dependents(deps, show_pinned_summary:)
      pinned      = deps.pinned
      skipped     = deps.skipped
      if pinned.present? && show_pinned_summary
        plural = Utils.pluralize("dependent", pinned.count)
        opoo "Not upgrading #{pinned.count} pinned #{plural}:"
        puts(pinned.map do |f|
          "#{f.full_specified_name} #{f.pkg_version}"
        end.join(", "))
      end
      return if skipped.blank?

      opoo <<~EOS
        The following dependents of upgraded formulae are outdated but will not
        be upgraded because they are not bottled:
          #{skipped.join("\n  ")}
      EOS
    end
    private_class_method :report_skipped_dependents
  end
end
