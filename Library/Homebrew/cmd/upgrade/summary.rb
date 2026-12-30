# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig { returns(FinalUpgradeSummary) }
      def final_upgrade_summary
        @final_upgrade_summary ||= T.let(FinalUpgradeSummary.new, T.nilable(FinalUpgradeSummary))
        @final_upgrade_summary
      end

      sig {
        params(
          context:                   FormulaeUpgradeContext,
          include_sizes:             T::Boolean,
          formulae_installer:        T.nilable(T::Array[FormulaInstaller]),
          version_changes:           T.nilable(T::Array[VersionChange]),
          dependent_version_changes: T.nilable(T::Array[VersionChange]),
        ).void
      }
      def record_formula_upgrade_summary(context, include_sizes: false, formulae_installer: nil, version_changes: nil,
                                         dependent_version_changes: nil)
        summary = final_upgrade_summary
        formulae_installer ||= context.formulae_installer
        upgrade_formulae = formulae_installer.map(&:formula)
        dependent_formulae = context.dependants.upgradeable
        summary.version_changes.concat(version_changes || formula_version_changes(upgrade_formulae, include_sizes:))
        summary.dependent_version_changes.concat(
          dependent_version_changes || formula_version_changes(dependent_formulae, include_sizes:),
        )
        summary.pinned_formulae.concat((context.pinned_formulae + context.dependants.pinned).map do |formula|
          unchanged_version(formula)
        end)

        formulae = context.formulae_to_install + context.pinned_formulae +
                   context.dependants.upgradeable + context.dependants.pinned
        summary.pin_blocked_formulae.concat(formulae.filter_map do |formula|
          unchanged_version(formula) if FormulaInstaller.blocked_by_pinned_dependencies.include?(formula)
        end)
        summary.deprecated.concat(formulae.filter_map do |formula|
          formula.full_specified_name if formula.deprecated?
        end)
        summary.disabled.concat(formulae.filter_map do |formula|
          formula.full_specified_name if formula.disabled?
        end)
        summary.source_build_formulae.concat(Install.source_build_formulae(formulae_installer))
      end

      sig { params(dry_run: T::Boolean, show_upgrade_summary: T::Boolean).void }
      def show_final_upgrade_summary(dry_run: args.dry_run?, show_upgrade_summary: args.dry_run?)
        summary = final_upgrade_summary
        return if summary.empty?

        package_count = Homebrew.messages.package_count - @initial_package_count
        @displayed_upgrade_summary_sections.clear if package_count >= 2
        show_upgrade_summary ||= !dry_run && package_count >= 2

        named = args.named.present?
        version_changes = named ? summary.version_changes : summary.all_version_changes
        action = dry_run ? "Would upgrade" : "Upgraded"
        sections = T.let([], T::Array[[String, T::Array[VersionChange]]])
        if show_upgrade_summary && version_changes.present?
          version_change_count = version_changes.uniq.count
          requested_prefix = named ? "requested " : ""
          sections << [
            "#{action} #{version_change_count} " \
            "#{requested_prefix}outdated #{Utils.pluralize("package", version_change_count)}",
            version_changes.uniq,
          ]
        end
        if show_upgrade_summary && named && summary.dependent_version_changes.present?
          dependent_count = summary.dependent_version_changes.uniq.count
          sections << [
            "#{action} #{dependent_count} #{Utils.pluralize("dependent", dependent_count)}",
            summary.dependent_version_changes.uniq,
          ]
        end
        pinned = pinned_version_changes(summary)
        if pinned.present?
          pinned_count = pinned.count
          sections << [
            "#{pinned_count} Pinned #{Utils.pluralize("package", pinned_count)} not upgraded",
            pinned,
          ]
        end
        if summary.pin_blocked_formulae.present?
          blocked_count = summary.pin_blocked_formulae.uniq.count
          noun = Utils.pluralize("package", blocked_count).capitalize
          sections << [
            "#{blocked_count} #{noun} not upgraded because of pinned dependencies",
            summary.pin_blocked_formulae.uniq,
          ]
        end
        sections.reject! { |title, changes| @displayed_upgrade_summary_sections[title] == changes }
        aligned_with = summary.dependencies.values.flatten + sections.flat_map(&:last)
        Install.print_dry_run_dependency_summary(summary.dependencies, aligned_with:)
        sections.each do |title, changes|
          oh1 title
          puts Formatter.version_changes(changes, aligned_with:)
          @displayed_upgrade_summary_sections[title] = changes
        end
        deprecate_disable_summary = summary.deprecated.map { |item| "#{item} (deprecated)" } +
                                    summary.disabled.map { |item| "#{item} (disabled)" }
        deprecate_disable_count = deprecate_disable_summary.uniq.count
        show_final_upgrade_summary_section(
          "#{deprecate_disable_count} Deprecated or disabled #{Utils.pluralize("package", deprecate_disable_count)}",
          deprecate_disable_summary,
        )
        show_final_upgrade_summary_section(
          Install.source_build_heading(summary.source_build_formulae.uniq.count, dry_run:),
          summary.source_build_formulae,
        )
      end

      private

      sig { params(formula: Formula).returns(VersionChange) }
      def unchanged_version(formula)
        version_change = Upgrade.formula_version_change(formula)
        VersionChange.new(name:        version_change.name,
                          new_version: version_change.old_version || version_change.new_version)
      end

      sig { params(summary: FinalUpgradeSummary).returns(T::Array[VersionChange]) }
      def pinned_version_changes(summary)
        formula_names = summary.pinned_formulae.map(&:name)
        casks = summary.pinned_casks.uniq.map do |change|
          next change if formula_names.exclude?(change.name)

          VersionChange.new(name: "#{change.name} (cask)", new_version: change.new_version)
        end
        summary.pinned_formulae.uniq + casks
      end

      sig { params(title: String, items: T::Array[String]).void }
      def show_final_upgrade_summary_section(title, items)
        items = items.uniq
        return if items.empty? || @displayed_upgrade_summary_sections[title] == items

        oh1 title
        puts items.join("\n")
        @displayed_upgrade_summary_sections[title] = items
      end
    end
  end
end
