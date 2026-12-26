# typed: strict
# frozen_string_literal: true

class Dependency
  sig { returns(Formula) }
  def to_installed_formula
    raise FormulaUnavailableError, name unless formula_name?

    formula = Formulary.resolve(name)
    formula.build = BuildOptions.new(options, formula.options)
    formula
  end

  # Loads the formula with the options declared on this dependency.
  # @api public
  sig { returns(Formula) }
  def to_formula
    raise FormulaUnavailableError, name unless formula_name?

    formula = Formulary.factory(name, warn: false)
    formula.build = BuildOptions.new(options, formula.options)
    formula
  end

  sig { returns(T::Array[Formulary::FormulaLoader]) }
  def formula_loaders
    [Formulary.loader_for(name, warn: false)]
  rescue TapFormulaAmbiguityError => e
    e.loaders
  end

  sig { returns(T::Boolean) }
  def untrusted?
    return false if Homebrew::EnvConfig.no_require_tap_trust?

    formula_loaders.any? do |loader|
      tap = loader.tap
      next false unless tap

      !Homebrew::Trust.trusted?(:formula, "#{tap}/#{loader.name}")
    end
  end

  # Whether {#name} is a formula name rather than a path, URL or bottle that `Formulary` would load.
  # Names from install receipts and bottle manifests can be written by sandboxed package code.
  sig { returns(T::Boolean) }
  def formula_name?
    formula_name = tap ? Utils.name_from_full_name(name) : name
    formula_name.match?(/\A#{HOMEBREW_TAP_FORMULA_NAME_REGEX}\z/o) &&
      Utils::INVALID_PATH_COMPONENTS.exclude?(formula_name) &&
      File.extname(formula_name) != ".rb" && !formula_name.match?(HOMEBREW_BOTTLES_EXTNAME_REGEX)
  end

  sig {
    params(
      minimum_version:               T.nilable(Version),
      minimum_revision:              T.nilable(Integer),
      minimum_compatibility_version: T.nilable(Integer),
      bottle_os_version:             T.nilable(String),
    ).returns(T::Boolean)
  }
  def installed?(minimum_version: nil, minimum_revision: nil, minimum_compatibility_version: nil,
                 bottle_os_version: nil)
    formula = begin
      to_installed_formula
    rescue FormulaUnavailableError
      nil
    end
    return false unless formula

    # If the opt prefix doesn't exist: we likely have an incomplete installation.
    return false unless formula.opt_prefix.exist?

    return true if formula.latest_version_installed?

    return false if minimum_version.blank? && minimum_compatibility_version.blank?

    installed_keg = formula.any_installed_keg
    return false unless installed_keg

    # If the keg name doesn't match, we may have moved from an alias to a full formula and need to upgrade.
    return false unless formula.possible_names.include?(installed_keg.name)

    # If both the formula and minimum dependency have a compatibility_version set,
    # and they match, the dependency is satisfied regardless of version/revision.
    if minimum_compatibility_version.present? && formula.compatibility_version.present?
      installed_tab = Tab.for_keg(installed_keg)
      installed_compatibility_version = installed_tab.source.dig("versions", "compatibility_version")

      # If installed version has same compatibility_version as required, it's compatible
      return true if installed_compatibility_version == minimum_compatibility_version &&
                     formula.compatibility_version == minimum_compatibility_version
    end

    return false if minimum_version.blank?

    installed_version = installed_keg.version

    # Tabs prior to 4.1.18 did not have revision or pkg_version fields.
    # As a result, we have to be more conversative when we do not have
    # a minimum revision from the tab and assume that if the formula has a
    # the same version and a non-zero revision that it needs upgraded.
    if minimum_revision.present?
      minimum_pkg_version = PkgVersion.new(minimum_version, minimum_revision)
      installed_version >= minimum_pkg_version
    elsif installed_version.version == minimum_version
      formula.revision.zero?
    else
      installed_version.version > minimum_version
    end
  end

  sig {
    params(
      minimum_version:               T.nilable(Version),
      minimum_revision:              T.nilable(Integer),
      minimum_compatibility_version: T.nilable(Integer),
      bottle_os_version:             T.nilable(String),
    ).returns(T::Boolean)
  }
  def satisfied?(minimum_version: nil, minimum_revision: nil,
                 minimum_compatibility_version: nil, bottle_os_version: nil)
    installed?(minimum_version:, minimum_revision:, minimum_compatibility_version:, bottle_os_version:) &&
      missing_options.empty?
  end

  sig { returns(Options) }
  def missing_options
    formula = to_installed_formula
    required = options
    required &= formula.options.to_a
    required -= Tab.for_formula(formula).used_options
    required
  end
end
