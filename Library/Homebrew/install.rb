# typed: strict
# frozen_string_literal: true

require "utils/text"

require "diagnostic"
require "diagnostic/finding"
require "fileutils"
require "hardware"
require "development_tools"
require "upgrade"
require "download_queue"
require "ask"
require "cleanup"
require "messages"
require "utils/output"
require "utils/topological_hash"
require "install/check"
require "api/source_download"
require "utils/analytics"
require "install/casks"
require "install/dry_run"
require "install/fetch"
require "install/formula_installers"
require "install/prompt"

module Homebrew
  # Helper module for performing (pre-)install checks.
  module Install
    extend Utils::Output::Mixin

    autoload :FetchResult, "install/fetch_result"

    DependencySummary = T.type_alias { T::Hash[Symbol, T::Array[VersionChange]] }
    VersionChangeSection = T.type_alias { [String, T::Array[VersionChange]] }

    sig {
      params(formula_installers: T::Array[FormulaInstaller], verbose: T::Boolean, dry_run: T::Boolean,
             dry_run_action: String, cleanup: T::Boolean,
             planned_version_changes: T::Array[VersionChange]).returns(T::Array[Formula])
    }
    def self.install_formulae(formula_installers, verbose: false, dry_run: false, dry_run_action: "install",
                              cleanup: true, planned_version_changes: [])
      return [] if formula_installers.empty?

      if dry_run
        print_dry_run_formulae(formula_installers, dry_run_action:, planned_version_changes:)
        return []
      end

      installed_formulae = T.let([], T::Array[Formula])
      formula_installers.each do |fi|
        formula = fi.formula
        upgrade = formula.linked? && formula.outdated? && !formula.head? && !Homebrew::EnvConfig.no_install_upgrade?
        install_formula(fi, upgrade:)
        Cleanup.install_formula_clean!(formula) if cleanup
        installed_formulae << formula
      rescue BuildError => e
        Utils::Analytics.report_build_error(e)
        e.dump(verbose:)
        puts
        Homebrew.failed = true
      rescue => e
        # Keep a single failed install (e.g. a bottle that fails to extract)
        # from aborting the rest of the batch while still failing the run.
        ofail "#{fi.formula.full_specified_name}: #{e}"
      end
      installed_formulae
    end

    sig {
      params(formula_installers: T::Array[FormulaInstaller], dry_run_action: String,
             planned_version_changes: T::Array[VersionChange]).void
    }
    private_class_method def self.print_dry_run_formulae(formula_installers, dry_run_action:,
                                                         planned_version_changes:)
      groups = group_by_install_action(formula_installers, dry_run_action)
      sections = groups.sort.map do |action, group|
        formula_count = Utils.pluralize("formula", group.count, include_count: true)
        version_changes = group.map do |installer|
          formula = installer.formula
          size = bottle_download_size(formula, debug: installer.debug?) if installer.pour_bottle?
          if action == "upgrade"
            Upgrade.formula_version_change(formula, size:)
          else
            VersionChange.new(name: formula.full_specified_name, new_version: formula.pkg_version.to_s, size:)
          end
        end
        ["Would #{action} #{formula_count}:", version_changes]
      end

      formula_installers.each do |installer|
        next if installer.ignore_deps?

        dependency_summary = { install: [], upgrade: [] }
        print_dry_run_dependencies(installer.formula, installer.compute_dependencies,
                                   dependency_summary:) do |dependency|
          Upgrade.formula_version_change(dependency)
        end
        sections.concat(dry_run_dependency_sections(dependency_summary, formula: installer.formula))
      end
      source_builds = source_build_formulae(formula_installers)
      sections = sections.map { |title, changes| [title, mark_source_builds(changes, source_builds)] }
      planned_version_changes.concat(sections.flat_map(&:last))
      print_version_change_sections(sections, aligned_with: planned_version_changes)
    end

    sig {
      params(formula_installers: T::Array[FormulaInstaller], dry_run_action: String)
        .returns(T::Hash[String, T::Array[FormulaInstaller]])
    }
    private_class_method def self.group_by_install_action(formula_installers, dry_run_action)
      formula_installers.reject(&:only_deps?).group_by do |installer|
        installed_version = Upgrade.installed_version(installer.formula) if dry_run_action == "install"
        if installed_version && installed_version != installer.formula.pkg_version
          "upgrade"
        else
          dry_run_action
        end
      end
    end
  end
end

require "extend/os/install"
