# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    # If asking the user is enabled, show dry-run information.
    sig {
      params(
        formulae_installer:         T::Array[FormulaInstaller],
        dependants:                 Homebrew::Upgrade::Dependents,
        flags:                      T::Array[String],
        force_bottle:               T::Boolean,
        build_from_source_formulae: T::Array[String],
        interactive:                T::Boolean,
        keep_tmp:                   T::Boolean,
        debug_symbols:              T::Boolean,
        force:                      T::Boolean,
        debug:                      T::Boolean,
        quiet:                      T::Boolean,
        verbose:                    T::Boolean,
        prompt:                     T::Boolean,
        action:                     String,
      ).void
    }
    def self.ask_formulae(formulae_installer, dependants,
                          flags: [],
                          force_bottle: false,
                          build_from_source_formulae: [],
                          interactive: false,
                          keep_tmp: false,
                          debug_symbols: false,
                          force: false,
                          debug: false,
                          quiet: false,
                          verbose: false,
                          prompt: true,
                          action: "installation")
      return if formulae_installer.empty?
      return if prompt && !formulae_ask_prompt_needed?(formulae_installer, dependants)

      planned_version_changes = dependants.upgradeable.map { |formula| Upgrade.formula_version_change(formula) }
      install_formulae(formulae_installer, dry_run: true, dry_run_action: dry_run_action(action),
                       planned_version_changes:)

      Upgrade.upgrade_dependents(
        Homebrew::Upgrade::Dependents.new(
          upgradeable: dependants.upgradeable.dup,
          pinned:      dependants.pinned.dup,
          skipped:     dependants.skipped.dup,
        ),
        formulae_installer.map(&:formula),
        flags:,
        dry_run:                    true,
        force_bottle:,
        build_from_source_formulae:,
        interactive:,
        keep_tmp:,
        debug_symbols:,
        force:,
        debug:,
        quiet:,
        verbose:,
        planned_version_changes:,
      )

      ask_input(action:) if prompt
    end

    sig {
      params(
        planned_names:   T::Array[String],
        requested_names: T::Array[String],
        force:           T::Boolean,
        named:           T::Boolean,
      ).returns(T::Boolean)
    }
    def self.ask_prompt_needed?(planned_names:, requested_names:, force: false, named: true)
      return false if planned_names.empty?
      return true if force
      return true unless named

      planned_names.any? { |planned_name| requested_names.exclude?(planned_name) }
    end

    sig {
      params(
        formulae_installer: T::Array[FormulaInstaller],
        dependants:         Homebrew::Upgrade::Dependents,
      ).returns(T::Boolean)
    }
    def self.formulae_ask_prompt_needed?(formulae_installer, dependants)
      formulae_installer.any? do |formula_installer|
        !formula_installer.ignore_deps? && formula_installer.compute_dependencies.present?
      end ||
        dependants.upgradeable.present?
    end

    sig { params(action: String).void }
    def self.ask(action: "installation")
      ask_input(action:)
    end

    sig { params(action: String).void }
    def self.ask_input(action: "installation")
      Homebrew::Ask.confirm?(action:)
      nil
    end
    private_class_method :ask_input
  end
end
