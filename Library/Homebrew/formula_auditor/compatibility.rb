# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_compatibility_version
      return unless @git

      tap = formula.tap
      return if tap.nil?
      return unless tap.git?

      _, base_ref_version_info = committed_version_info
      return if base_ref_version_info.empty?

      previous_compatibility_version = base_ref_version_info[:compatibility_version].to_i
      current_compatibility_version = formula.compatibility_version || previous_compatibility_version

      if current_compatibility_version < previous_compatibility_version
        problem "`compatibility_version` should not decrease " \
                "from #{previous_compatibility_version} to #{current_compatibility_version}"
        return
      elsif current_compatibility_version > (previous_compatibility_version + 1)
        problem "`compatibility_version` should only increment by 1"
        return
      end

      compatibility_increment = current_compatibility_version - previous_compatibility_version
      return if compatibility_increment.zero?

      # Tabs from before a first `compatibility_version` can't match it, so adding one alone rebuilds nothing.
      first_compatibility_version = base_ref_version_info[:compatibility_version].nil?
      return if first_compatibility_version && base_ref_version_info[:version] == formula.stable&.version
      return unless formula.valid_platform?

      return if runtime_dependency_revision_bumped?(tap)

      problem "`compatibility_version` increased from #{previous_compatibility_version} to " \
              "#{current_compatibility_version} but no recursive runtime dependent formulae increased " \
              "`revision` by 1 in this PR. Only bump `compatibility_version` when at least one recursive " \
              "runtime dependent needs a `revision` bump. " \
              "See #{Formatter.url("https://docs.brew.sh/Formula-Cookbook#compatibility_version")}."
    end

    sig { void }
    def audit_dependencies_compatibility_version
      return if !formula.core_formula? || (!@git && !@new_formula_inclusive)

      _, base_ref_version_info = committed_version_info
      previous_dependency_names = base_ref_version_info.fetch(:dependency_names, [])
      formula.deps.each do |dep|
        next if dep.implicit? || previous_dependency_names.include?(dep.name)

        dependency = dep.to_formula
        next if !dependency.core_formula? || dependency.compatibility_version

        problem "`#{dependency.name}` should define `compatibility_version 1` now that `#{formula.name}` " \
                "depends on it. See #{Formatter.url("https://docs.brew.sh/Formula-Cookbook#compatibility_version")}."
      rescue FormulaUnavailableError
        next
      end
    end

    private

    sig { params(tap: Tap).returns(T::Boolean) }
    def runtime_dependency_revision_bumped?(tap)
      changed_formulae_paths(tap).any? do |path|
        changed_formula = Formulary.from_tap_path(path)
        next if changed_formula.name == formula.name

        dependencies = changed_formula.runtime_dependencies(read_from_tab: false, undeclared: false).map(&:name)
        # Only formulae that need the audited formula at runtime (recursively) can justify the bump.
        next unless dependencies.include?(formula.name)

        _, base_ref_dependent_version_info = committed_version_info(formula: changed_formula)
        previous_revision = base_ref_dependent_version_info[:revision].to_i
        current_revision = changed_formula.revision
        current_revision == previous_revision + 1
      end
    end
  end
end
