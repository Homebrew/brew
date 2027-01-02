# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_stable_version
      return unless (stable = formula.stable)

      return unless (current_version = stable.version)

      current_version_scheme = formula.version_scheme

      previous_version_info, base_ref_version_info = committed_version_info
      return unless (base_ref_version = base_ref_version_info[:version])

      if current_version == base_ref_version && current_version.to_s != base_ref_version.to_s
        problem "Stable: version should not change from #{base_ref_version} to #{current_version}"
      elsif current_version < base_ref_version && current_version_scheme == previous_version_info[:version_scheme]
        problem "Stable: version should not decrease (from #{base_ref_version} to #{current_version})"
      end
    end

    sig { void }
    def audit_revision
      new_formula_problem("New formulae should not define a revision.") if @new_formula && !formula.revision.zero?

      return unless @git

      tap = formula.tap
      return if tap.nil?
      return unless tap.git?

      check_revision_changes(tap)
    end

    sig { void }
    def audit_version_scheme
      current_version_scheme = formula.version_scheme

      _, base_ref_version_info = committed_version_info
      previous_version_scheme = base_ref_version_info[:version_scheme]
      return if previous_version_scheme.nil?

      if current_version_scheme < previous_version_scheme
        problem "`version_scheme` should not decrease (from #{previous_version_scheme} to #{current_version_scheme})"
      elsif current_version_scheme > (previous_version_scheme + 1)
        problem "`version_scheme` should only increment by 1"
      end
    end

    sig { void }
    def audit_unconfirmed_checksum_change
      return unless (current_stable = formula.stable)

      current_version = current_stable.version
      current_checksum = current_stable.checksum
      current_url = current_stable.url

      _, base_ref_version_info = committed_version_info
      base_ref_checksum = base_ref_version_info[:checksum]

      if current_version == base_ref_version_info[:version] &&
         current_url == base_ref_version_info[:url] &&
         current_checksum.present? && base_ref_checksum.present? &&
         current_checksum != base_ref_checksum
        problem(
          "stable sha256 changed without the url/version also changing; " \
          "please create an issue upstream to rule out malicious " \
          "circumstances and to find out why the file changed.",
        )
      end
    end

    private

    sig { params(tap: Tap).void }
    def check_revision_changes(tap)
      return unless (stable = formula.stable)

      current_version = stable.version
      current_revision = formula.revision

      previous_version_info, base_ref_version_info = committed_version_info

      previous_version = previous_version_info[:version]
      previous_revision = previous_version_info[:revision]
      base_ref_version = base_ref_version_info[:version]
      base_ref_revision = base_ref_version_info[:revision]

      if (previous_version != base_ref_version || current_version != base_ref_version) &&
         !current_revision.zero? && current_revision == base_ref_revision && current_revision == previous_revision
        problem "`revision #{current_revision}` should be removed"
      elsif current_version == previous_version && previous_revision && current_revision < previous_revision
        problem "`revision` should not decrease (from #{previous_revision} to #{current_revision})"
      elsif base_ref_revision && current_revision > (base_ref_revision + 1)
        problem "`revision` should only increment by 1"
      end

      revision_increment = current_revision - previous_revision.to_i
      return if revision_increment != 1

      check_compatibility_bumps(tap)
    end

    sig { params(tap: Tap).void }
    def check_compatibility_bumps(tap)
      dependency_names = formula.runtime_dependencies(read_from_tab: false, undeclared: false).map(&:name)
      return if dependency_names.empty?

      changed_dependency_paths = changed_formulae_paths(tap, only_names: dependency_names)
      return if changed_dependency_paths.empty?

      missing_compatibility_bumps = changed_dependency_paths.filter_map do |path|
        changed_formula = Formulary.from_tap_path(path)
        # Each changed dependency that updates its version must raise its compatibility_version by exactly one.
        _, base_ref_dependency_version_info = committed_version_info(formula: changed_formula)
        previous_dependency_version = base_ref_dependency_version_info[:version]
        current_dependency_version = changed_formula.stable&.version
        if previous_dependency_version.present? && current_dependency_version.present? &&
           current_dependency_version == previous_dependency_version
          next
        end

        previous_compatibility_version = base_ref_dependency_version_info[:compatibility_version] || 0
        current_compatibility_version = changed_formula.compatibility_version || 0
        next if current_compatibility_version == previous_compatibility_version + 1

        expected_compatibility_version = previous_compatibility_version + 1
        "#{changed_formula.name} (#{previous_compatibility_version} to #{expected_compatibility_version})"
      end
      return if missing_compatibility_bumps.empty? || !formula.core_formula?

      problem "`revision` increased but changed recursive dependencies must increase `compatibility_version` by 1 " \
              "in the same PR: #{missing_compatibility_bumps.join(", ")}. " \
              "See #{Formatter.url("https://docs.brew.sh/Formula-Cookbook#compatibility_version")}."
    end
  end
end
