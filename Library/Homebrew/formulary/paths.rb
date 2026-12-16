# typed: strict
# frozen_string_literal: true

module Formulary
  # @api private
  # Load a parent-selected Ruby source file. Homebrew/brew callers only.
  T::Sig::WithoutRuntime.sig {
    params(path: T.any(Pathname, String), spec: Symbol, alias_path: T.nilable(T.any(Pathname, String)),
           force_bottle: T::Boolean, flags: T::Array[String], ignore_errors: T::Boolean)
      .returns(Formula)
  }
  def self.from_path(path, spec = :stable, alias_path: nil, force_bottle: false,
                     flags: [], ignore_errors: false)
    cache_key = "path:#{path}-#{spec}-#{alias_path}"
    return factory_cache.fetch(cache_key) if factory_cached? && factory_cache.key?(cache_key)

    loader = FromPathLoader.from_path(path) || NullLoader.new(path)
    formula = loader.get_formula(spec, alias_path:, force_bottle:, flags:, ignore_errors:)
    factory_cache[cache_key] ||= formula if factory_cached?
    formula
  end

  # @api private
  # Load a local bottle explicitly selected for installation.
  T::Sig::WithoutRuntime.sig {
    params(path: T.any(Pathname, String), spec: Symbol,
           force_bottle: T::Boolean, flags: T::Array[String]).returns(Formula)
  }
  def self.from_bottle(path, spec = :stable, force_bottle: false, flags: [])
    loader = FromBottleLoader.from_path(path) || NullLoader.new(path)
    loader.get_formula(spec, force_bottle:, flags:)
  end

  # Return whether given rack is keg-only.
  sig { params(rack: Pathname).returns(T::Boolean) }
  def self.keg_only?(rack)
    Formulary.from_rack(rack).keg_only?
  rescue FormulaUnavailableError, TapFormulaAmbiguityError
    false
  end

  # @api private
  # Return a {Formula} instance directly from contents.
  T::Sig::WithoutRuntime.sig {
    params(
      name:          String,
      path:          Pathname,
      contents:      String,
      spec:          Symbol,
      alias_path:    T.nilable(Pathname),
      tap:           T.nilable(Tap),
      force_bottle:  T::Boolean,
      flags:         T::Array[String],
      ignore_errors: T::Boolean,
      from_metadata: T::Boolean,
    ).returns(Formula)
  }
  def self.from_contents(
    name,
    path,
    contents,
    spec = :stable,
    alias_path: nil,
    tap: nil,
    force_bottle: false,
    flags: [],
    ignore_errors: false,
    from_metadata: false
  )
    FormulaContentsLoader.new(name, path, contents, tap:, from_metadata:)
                         .get_formula(spec, alias_path:, force_bottle:, flags:, ignore_errors:)
  end

  sig { params(ref: String).returns(Pathname) }
  def self.to_rack(ref)
    # If using a fully-scoped reference, check the formula can be resolved to
    # reject a bogus reference like `fake/tap/hello`. An untrusted tap is no
    # barrier to uninstalling an installed formula: this error only fires once
    # the formula file exists and is raised before the file is evaluated.
    begin
      factory(ref) if ref.include? "/"
    rescue Homebrew::UntrustedTapError
      nil
    end

    # Check whether the rack with the given name exists.
    if (rack = HOMEBREW_CELLAR/File.basename(ref, ".rb")).directory?
      return Utils::Path.resolved_path(rack)
    end

    # Use canonical name to locate rack.
    rack = Utils::Path.resolved_path(HOMEBREW_CELLAR/canonical_name(ref))
    return rack if rack.directory?

    possible_rack = begin
      formula = factory(ref)
      possible_names = formula.possible_names.reject { |name| (HOMEBREW_CELLAR/name).symlink? }
      installed_kegs = formula.installed_kegs(possible_names)
      matching_racks = installed_kegs.group_by(&:rack).filter_map do |installed_rack, kegs|
        next if installed_rack.symlink? || kegs.any? { |keg| keg.tab.tap != formula.tap }

        installed_rack
      end
      matching_racks.first if matching_racks.one?
    rescue FormulaUnavailableError, TapFormulaAmbiguityError, Homebrew::UntrustedTapError,
           JSON::ParserError, SystemCallError
      nil
    end
    possible_rack || rack
  end

  sig { params(ref: String).returns(String) }
  def self.canonical_name(ref)
    loader_for(ref).name
  rescue TapFormulaAmbiguityError
    # If there are multiple tap formulae with the name of ref,
    # then ref is the canonical name
    ref.downcase
  end

  sig { params(ref: String).returns(Pathname) }
  def self.path(ref)
    loader_for(ref).path
  end
end
