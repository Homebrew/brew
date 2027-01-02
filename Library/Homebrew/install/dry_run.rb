# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    sig { params(formula_names: T::Array[String], cask_names: T::Array[String]).returns(T.nilable(String)) }
    def self.combined_fetch_downloads_heading(formula_names: [], cask_names: [])
      combined_fetch_targets = formula_names.map { |name| Formatter.identifier(name) } +
                               cask_names.map { |name| Formatter.identifier(name) }
      return if combined_fetch_targets.empty?

      "Fetching downloads for: #{Utils::Text.to_sentence(combined_fetch_targets)}"
    end

    sig {
      params(
        formula:            Formula,
        dependencies:       T::Array[Dependency],
        skip_formula_names: T::Array[String],
        dependency_summary: T.nilable(DependencySummary),
        _block:             T.proc.params(arg0: Formula).returns(VersionChange),
      ).void
    }
    def self.print_dry_run_dependencies(formula, dependencies, skip_formula_names: [], dependency_summary: nil,
                                        &_block)
      return if dependencies.empty?

      entries = dependencies.filter_map do |dep|
        dependency = dep.to_formula
        next if skip_formula_names.include?(dependency.full_name)

        [dependency.any_version_installed?, yield(dependency)]
      end

      upgrade, install = entries.partition(&:first)
      summary = { install: install.map(&:last), upgrade: upgrade.map(&:last) }
      if dependency_summary
        summary.each { |verb, group| dependency_summary.fetch(verb).concat(group) }
      else
        print_dry_run_dependency_summary(summary, formula:)
      end
    end

    # The size of the bottle that would be downloaded for a formula, if known.
    sig { params(formula: Formula, debug: T::Boolean).returns(T.nilable(String)) }
    def self.bottle_download_size(formula, debug: false)
      return if formula.local_bottle_path
      return unless (bottle = formula.bottle)

      bottle.fetch_tab(quiet: !debug)
      return unless (download_size = bottle.bottle_size)

      Formatter.disk_usage_readable(download_size.to_i)
    rescue DownloadError, ChecksumMismatchError, Resource::BottleManifest::Error
      nil
    end

    # The formulae, dependencies included, that would be
    # built from source rather than poured from a bottle.
    # A formula from another tap only counts when its tap has a bottle for it,
    # as one without any bottle may install a prebuilt binary.
    sig { params(formula_installers: T::Array[FormulaInstaller]).returns(T::Array[String]) }
    def self.source_build_formulae(formula_installers)
      formula_installers.flat_map do |installer|
        formulae = if installer.ignore_deps?
          [installer.formula]
        else
          dependencies = installer.compute_dependencies.map(&:to_formula)
          installer.only_deps? ? dependencies : [installer.formula, *dependencies]
        end
        formulae.filter_map do |formula|
          next if !formula.core_formula? && !formula.bottle_defined?
          next if installer.install_bottle_for?(formula, installer.effective_build_options_for(formula))

          formula.full_specified_name
        end
      end.uniq
    end

    # Mark the version changes of the formulae built from source.
    sig {
      params(version_changes: T::Array[VersionChange], source_builds: T::Array[String])
        .returns(T::Array[VersionChange])
    }
    def self.mark_source_builds(version_changes, source_builds)
      version_changes.map do |change|
        next change if source_builds.exclude?(change.name)

        change.with(from_source: true)
      end
    end

    sig {
      params(summary: DependencySummary, formula: T.nilable(Formula)).returns(T::Array[VersionChangeSection])
    }
    def self.dry_run_dependency_sections(summary, formula: nil)
      { install: summary.fetch(:install), upgrade: summary.fetch(:upgrade) }.filter_map do |verb, group|
        group = group.uniq
        next if group.empty?

        dependency_count = Utils.pluralize("dependency", group.count, include_count: true)
        dependent_suffix = formula ? " for #{formula.name}" : ""
        ["Would #{verb} #{dependency_count}#{dependent_suffix}:", group]
      end
    end

    sig {
      params(summary: DependencySummary, formula: T.nilable(Formula), aligned_with: T::Array[VersionChange]).void
    }
    def self.print_dry_run_dependency_summary(summary, formula: nil, aligned_with: summary.values.flatten)
      print_version_change_sections(dry_run_dependency_sections(summary, formula:), aligned_with:)
    end

    # Print titled lists of version changes with columns aligned across the lists.
    sig { params(sections: T::Array[VersionChangeSection], aligned_with: T::Array[VersionChange]).void }
    def self.print_version_change_sections(sections, aligned_with:)
      lines = Formatter.version_changes(sections.flat_map(&:last), aligned_with:)
      sections.each do |title, version_changes|
        ohai title
        puts lines.shift(version_changes.count)
      end
    end

    sig { params(action: String).returns(String) }
    def self.dry_run_action(action)
      case action
      when "reinstallation"
        "reinstall"
      when "upgrade"
        "upgrade"
      else
        "install"
      end
    end
    private_class_method :dry_run_action
  end
end
