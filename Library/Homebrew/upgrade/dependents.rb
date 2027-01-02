# typed: strict
# frozen_string_literal: true

module Homebrew
  module Upgrade
    sig {
      params(
        deps: Dependents, formulae: T::Array[Formula], flags: T::Array[String],
        force_bottle: T::Boolean, build_from_source_formulae: T::Array[String],
        interactive: T::Boolean, keep_tmp: T::Boolean, debug_symbols: T::Boolean,
        force: T::Boolean, debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean
      ).returns(T::Array[FormulaInstaller])
    }
    def self.dependent_formula_installers(
      deps,
      formulae,
      flags:,
      force_bottle: false,
      build_from_source_formulae: [],
      interactive: false,
      keep_tmp: false,
      debug_symbols: false,
      force: false,
      debug: false,
      quiet: false,
      verbose: false
    )
      formula_names = formulae.map(&:full_name)
      formula_installers(
        deps.upgradeable.reject { |formula| formula_names.include?(formula.full_name) },
        flags:,
        force_bottle:,
        build_from_source_formulae:,
        dependents:                 true,
        interactive:,
        keep_tmp:,
        debug_symbols:,
        force:,
        debug:,
        quiet:,
        verbose:,
      )
    end

    sig {
      params(
        formulae: T::Array[Formula], flags: T::Array[String], dry_run: T::Boolean,
        ask: T::Boolean, installed_on_request: T::Boolean, force_bottle: T::Boolean,
        build_from_source_formulae: T::Array[String], interactive: T::Boolean,
        keep_tmp: T::Boolean, debug_symbols: T::Boolean, force: T::Boolean,
        debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean
      ).returns(Dependents)
    }
    def self.dependants(
      formulae,
      flags:,
      dry_run: false,
      ask: false,
      installed_on_request: false,
      force_bottle: false,
      build_from_source_formulae: [],
      interactive: false,
      keep_tmp: false,
      debug_symbols: false,
      force: false,
      debug: false,
      quiet: false,
      verbose: false
    )
      no_dependents = Dependents.new(upgradeable: [], pinned: [], skipped: [])
      if Homebrew::EnvConfig.no_installed_dependents_check?
        unless Homebrew::EnvConfig.no_env_hints?
          opoo <<~EOS
            `$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` is set: not checking for outdated
            dependents or dependents with broken linkage.
          EOS
        end
        return no_dependents
      end
      formulae_to_install = formulae.reject { |f| f.core_formula? && f.versioned_formula? }
      return no_dependents if formulae_to_install.empty?

      outdated, skipped = bottled_dependents(formulae_to_install)
      return no_dependents if outdated.blank?

      outdated -= formulae_to_install if dry_run
      upgradeable = outdated.reject(&:pinned?)
                            .sort { |a, b| depends_on(a, b) }
      pinned = outdated.select(&:pinned?)
                       .sort { |a, b| depends_on(a, b) }

      Dependents.new(upgradeable:, pinned:, skipped:)
    end

    sig { params(formulae_to_install: T::Array[Formula]).returns([T::Array[Formula], T::Array[Formula]]) }
    private_class_method def self.bottled_dependents(formulae_to_install)
      # TODO: this should be refactored to use FormulaInstaller new logic
      outdated = formulae_to_install.flat_map(&:runtime_installed_formula_dependents)
                                    .uniq
                                    .select(&:outdated?)

      # Ensure we never attempt a source build for outdated dependents of upgraded formulae.
      outdated.partition do |dependent|
        dependent.bottled? && dependent.deps.map(&:to_formula).all?(&:bottled?)
      end
    end

    sig { params(one: Formula, two: Formula).returns(Integer) }
    def self.depends_on(one, two)
      if one.any_installed_keg
            &.runtime_dependencies
            &.any? { |dependency| dependency["full_name"] == two.full_name }
        return 1
      end

      comparison = one <=> two
      raise ArgumentError, "Cannot compare #{one.full_name} with #{two.full_name}" if comparison.nil?

      comparison
    end
    private_class_method :depends_on
  end
end
