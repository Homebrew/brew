# typed: strict
# frozen_string_literal: true

module Formulary
  sig {
    params(name: String, spec: T.nilable(Symbol), force_bottle: T::Boolean, flags: T::Array[String]).returns(Formula)
  }
  def self.resolve(
    name,
    spec: nil,
    force_bottle: false,
    flags: []
  )
    if name.include?("/")
      f = resolve_installed_spec(factory(name, spec || :stable, force_bottle:, flags:), spec:)
    else
      rack = to_rack(name)
      alias_path = begin
        factory(name, force_bottle:, flags:).alias_path
      rescue FormulaUnavailableError
        nil
      end
      f = from_rack(rack, spec, alias_path:, force_bottle:, flags:)
    end

    # If this formula was installed with an alias that has since changed,
    # then it was specified explicitly in ARGV. (Using the alias would
    # instead have found the new formula.)
    #
    # Because of this, the user is referring to this specific formula,
    # not any formula targeted by the same alias, so in this context
    # the formula shouldn't be considered outdated if the alias used to
    # install it has changed.
    f.follow_installed_alias = false

    f
  end

  # @api private
  # Resolve the installed spec of a parent-selected source file.
  sig {
    params(path: T.any(String, Pathname), spec: T.nilable(Symbol), flags: T::Array[String]).returns(Formula)
  }
  def self.resolve_from_path(path, spec: nil, flags: [])
    formula = resolve_installed_spec(from_path(path, spec || :stable, flags:), spec:)
    formula.follow_installed_alias = false
    formula
  end

  sig { params(formula: Formula, spec: T.nilable(Symbol)).returns(Formula) }
  def self.resolve_installed_spec(formula, spec:)
    if formula.any_version_installed?
      tab = Tab.for_formula(formula)
      resolved_spec = spec || tab.spec
      case resolved_spec
      when :stable
        formula.active_spec = :stable if formula.stable
      when :head
        formula.active_spec = :head if formula.head
      end
      formula.build = tab
      if formula.head? && (tabfile = tab.tabfile)
        k = Keg.new(tabfile.parent)
        formula.version.update_commit(k.version.version.commit) if k.version.head?
      end
    end
    formula
  end
  private_class_method :resolve_installed_spec

  # Return a {Formula} instance for the given rack.
  #
  # @param spec when nil, will auto resolve the formula's spec.
  # @param alias_path will be used if the formula is found not to be
  #   installed and discarded if it is installed because the `alias_path` used
  #   to install the formula will be set instead.
  # @param from_cache restrict formula lookup to name-based loaders for cache cleanup.
  sig {
    params(
      rack:         Pathname,
      # Automatically resolves the formula's spec if not specified.
      spec:         T.nilable(Symbol),
      alias_path:   T.nilable(T.any(Pathname, String)),
      force_bottle: T::Boolean,
      flags:        T::Array[String],
      from_cache:   T::Boolean,
      keg:          T.nilable(Keg),
    ).returns(Formula)
  }
  def self.from_rack(rack, spec = nil, alias_path: nil, force_bottle: false, flags: [], from_cache: false,
                     keg: Keg.from_rack(rack))
    if keg
      current_from_keg(keg, spec, alias_path:, force_bottle:, flags:, from_cache:)
    else
      factory(rack.basename.to_s, spec || :stable, alias_path:,
              warn: false, force_bottle:, flags:)
    end
  end

  # Return the current {Formula} instance for the given keg, which may be a newer version.
  # @param from_cache restrict formula lookup to name-based loaders for cache cleanup.
  sig {
    params(
      keg:          Keg,
      # Automatically resolves the formula's spec if not specified.
      spec:         T.nilable(Symbol),
      alias_path:   T.nilable(T.any(Pathname, String)),
      force_bottle: T::Boolean,
      flags:        T::Array[String],
      from_cache:   T::Boolean,
    ).returns(Formula)
  }
  def self.current_from_keg(
    keg,
    spec = nil,
    alias_path: nil,
    force_bottle: false,
    flags: [],
    from_cache: false
  )
    tab = keg.tab
    tap = tab.tap
    spec ||= tab.spec

    formula_name = keg.rack.basename.to_s

    f = begin
      if tap.nil?
        factory(formula_name, spec, alias_path:, warn: false, force_bottle:, flags:)
      else
        begin
          factory("#{tap}/#{formula_name}", spec, alias_path:, warn: false, force_bottle:, flags:)
        rescue FormulaUnavailableError => e
          raise if Context.current.metadata_only? && e.is_a?(TapFormulaUnreadableError)

          # During untap, prefer the keg's own copy to a namesake from another tap.
          raise if Context.current.tolerate_formula_load_errors?

          # formula may be migrated to different tap. Try to search in core and all taps.
          factory(formula_name, spec, alias_path:, warn: false, force_bottle:, flags:)
        end
      end
    rescue FormulaUnavailableError => e
      raise if from_cache
      raise if Context.current.metadata_only? && e.is_a?(FormulaUnreadableErrorModule)

      from_path(Formulary.keg_formula_path(keg, keg.name), spec, alias_path:, force_bottle:, flags:)
    end
    with_keg_options(f, keg)
  end
end
