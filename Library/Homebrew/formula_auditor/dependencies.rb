# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_deps
      formula = self.formula
      @specs.each do |spec|
        # Check for things we don't like to depend on.
        # We allow non-Homebrew installs whenever possible.
        spec.declared_deps.each { |dep| check_dependency(dep, spec) }

        next unless @core_tap

        if spec.requirements.any? { |req| req.recommended? || req.optional? }
          problem "Formulae in homebrew/core should not have optional or recommended requirements"
        end
      end

      return unless @core_tap

      tap = formula.tap
      return if tap&.audit_exception :versioned_dependencies_conflicts_allowlist, formula.name

      # There are too many conflicts on Linux to check them there yet.
      # TODO: remove this and check these there too.
      return if Homebrew::SimulateSystem.simulating_or_running_on_linux?

      version_conflicts = conflicting_dependency_versions(formula, tap, staging_formula_name)

      return if version_conflicts.empty?

      return if formula.disabled?

      return if formula.deprecated? &&
                formula.deprecation_reason != DeprecateDisable::FORMULA_DEPRECATE_DISABLE_REASONS[:versioned_formula]

      problem <<~EOS
        #{formula.full_name} contains conflicting version recursive dependencies:
          #{version_conflicts.to_a.join ", "}
        View these with `brew deps --tree #{formula.full_name}`.
      EOS
    end

    sig { void }
    def audit_node_modules
      return unless @core_tap

      incompatible_license_packages = %w[
        @anthropic-ai/claude-agent-sdk
        @github/copilot
      ]

      incompatible_license_packages.each do |package|
        # Search every node_modules in libexec, not just npm's lib/node_modules.
        # Dot match includes .pnpm hoisted packages.
        next if formula.libexec.glob("**/node_modules/#{package}/", File::FNM_DOTMATCH).empty?

        problem <<~EOS
          Formula #{formula.name} uses #{package} which has an incompatible license.
          All installed npm dependencies must satisfy #{Formatter.url("https://docs.brew.sh/Licence-Guidelines")}
        EOS
      end
    end

    sig { void }
    def audit_gcc_dependency
      return unless @core_tap
      return unless Homebrew::SimulateSystem.simulating_or_running_on_linux?
      return unless linux_only_gcc_dep?(formula)
      # https://github.com/Homebrew/homebrew-core/pull/171634
      # https://github.com/nghttp2/nghttp2/issues/2194
      return if formula.tap&.audit_exception(:linux_only_gcc_dependency_allowlist, formula.name)

      problem "Formulae in homebrew/core should not have a Linux-only dependency on GCC."
    end

    sig { void }
    def audit_glibc
      return unless @core_tap
      return if formula.name != "glibc"
      # Also allow LINUX_GLIBC_NEXT_CI_VERSION for when we're upgrading.
      return if [OS::LINUX_GLIBC_CI_VERSION, OS::LINUX_GLIBC_NEXT_CI_VERSION].include?(formula.version.to_s)

      problem "The glibc version must match the system glibc used to build Linux bottles in CI " \
              "(#{OS::LINUX_GLIBC_CI_VERSION}). " \
              "The glibc formula lets users with older versions use these bottles."
    end

    private

    sig { params(formula: Formula, tap: T.nilable(Tap), staging_formula: T.nilable(String)).returns(T::Set[String]) }
    def conflicting_dependency_versions(formula, tap, staging_formula)
      version_hash = Hash.new { |versions, name| versions[name] = Set.new }
      version_conflicts = Set.new
      formula.runtime_formula_dependencies(undeclared: false).each do |f|
        name = f.name
        unversioned_name = name.partition("@").first
        next if unversioned_name == staging_formula
        # Allow use of the full versioned name (e.g. `python@3.99`) or an unversioned alias (`python`).
        next if tap&.audit_exception :versioned_formula_dependent_conflicts_allowlist, name
        next if tap&.audit_exception :versioned_formula_dependent_conflicts_allowlist, unversioned_name

        version_hash[unversioned_name] << name
        next if version_hash[unversioned_name].length < 2

        version_conflicts += version_hash[unversioned_name]
      end
      version_conflicts
    end

    sig { returns(T.nilable(String)) }
    def staging_formula_name
      # Skip the versioned dependencies conflict audit for *-staging branches.
      # This will allow us to migrate dependents of formulae like Python or OpenSSL
      # gradually over separate PRs which target a *-staging branch. See:
      #   https://github.com/Homebrew/homebrew-core/pull/134260
      if @tap_audit && (github_event_path = ENV.fetch("GITHUB_EVENT_PATH", nil)).present?
        # Read the base ref from `GITHUB_EVENT_PATH` because
        # `git branch --show-current` returns the default branch on PR branches.
        base = JSON.parse(File.read(github_event_path)).dig("pull_request", "base").to_h
        ref = base["ref"].to_s
        if ref.end_with?("-staging") && base.dig("repo", "owner", "login") == "Homebrew" &&
           base.dig("repo", "name") == "homebrew-core"
          # Support staging branches named `formula-staging` or `formula@version-staging`.
          ref.split(/-|@/, 2).first
        end
      end
    end

    sig { params(formula: Formula).returns(T::Boolean) }
    def linux_only_gcc_dep?(formula)
      odie "`#linux_only_gcc_dep?` works only on Linux!" if Homebrew::SimulateSystem.simulating_or_running_on_macos?
      return false if formula.deps.none? { |dep| dep.name == "gcc" && !dep.implicit? }

      variations = formula.to_hash_with_variations["variations"]
      # The formula has no variations, so all OS-version-arch triples depend on GCC.
      return false if variations.blank?

      MacOSVersion::SYMBOLS.keys.product(OnSystem::ARCH_OPTIONS).each do |os, arch|
        bottle_tag = Utils::Bottles::Tag.new(system: os, arch:)
        variation_dependencies = variations.dig(bottle_tag.to_sym, "dependencies")
        # This variation either:
        #   1. does not exist
        #   2. has no variation-specific dependencies
        # In either case, it matches Linux. We must check for `nil` because an empty
        # array indicates that this variation does not depend on GCC.
        return false if variation_dependencies.nil?
        # We found a non-Linux variation that depends on GCC.
        return false if variation_dependencies.include?("gcc")
      end

      true
    end
  end
end
