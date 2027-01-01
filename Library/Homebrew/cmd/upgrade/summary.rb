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
        version_changes ||= formula_version_changes(upgrade_formulae, include_sizes:)
        dependent_version_changes ||= formula_version_changes(dependent_formulae, include_sizes:)
        source_builds = Install.source_build_formulae(formulae_installer)
        source_built_dependants = context.dependent_formulae_installer.reject(&:pour_bottle?)
        source_builds += source_built_dependants.map { |installer| installer.formula.full_specified_name }
        summary.version_changes.concat(Install.mark_source_builds(version_changes, source_builds))
        summary.dependent_version_changes.concat(Install.mark_source_builds(dependent_version_changes, source_builds))
        summary.pinned_formulae.concat(unchanged_versions(context.pinned_formulae + context.dependants.pinned))

        formulae = context.formulae_to_install + context.pinned_formulae +
                   context.dependants.upgradeable + context.dependants.pinned
        summary.deprecated.concat(formulae.filter_map do |formula|
          formula.full_specified_name if formula.deprecated?
        end)
        summary.disabled.concat(formulae.filter_map do |formula|
          formula.full_specified_name if formula.disabled?
        end)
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
        sections = upgraded_dependency_sections(summary.dependencies, dry_run:, show_upgrade_summary:)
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
        pinned = summary.pinned_version_changes
        if pinned.present?
          pinned_count = pinned.count
          sections << [
            "#{pinned_count} Pinned #{Utils.pluralize("package", pinned_count)} not upgraded",
            pinned,
          ]
        end
        show_version_changes(summary, sections, dry_run:)
      end

      private

      sig {
        params(summary: FinalUpgradeSummary, sections: T::Array[[String, T::Array[VersionChange]]],
               dry_run: T::Boolean).void
      }
      def show_version_changes(summary, sections, dry_run:)
        sections.reject! { |title, changes| @displayed_upgrade_summary_sections[title] == changes }
        aligned_with = summary.dependencies.values.flatten + sections.flat_map(&:last)
        if dry_run
          Install.print_dry_run_dependency_summary(summary.dependencies, aligned_with:)
        end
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
      end

      sig {
        params(dependencies: Install::DependencySummary, dry_run: T::Boolean, show_upgrade_summary: T::Boolean)
          .returns(T::Array[Install::VersionChangeSection])
      }
      def upgraded_dependency_sections(dependencies, dry_run:, show_upgrade_summary:)
        return [] if dry_run || !show_upgrade_summary

        { install: "Installed", upgrade: "Upgraded" }.filter_map do |verb, dependency_action|
          version_changes = dependencies.fetch(verb).uniq
          next if version_changes.empty?

          dependency_count = Utils.pluralize("dependency", version_changes.count, include_count: true)
          ["#{dependency_action} #{dependency_count}", version_changes]
        end
      end

      sig { params(formulae: T::Array[Formula]).returns(T::Array[VersionChange]) }
      def unchanged_versions(formulae)
        formulae.map do |formula|
          version_change = Upgrade.formula_version_change(formula)
          VersionChange.new(name:        version_change.name,
                            new_version: version_change.old_version || version_change.new_version)
        end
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
