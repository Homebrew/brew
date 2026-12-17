# typed: strict
# frozen_string_literal: true

module InstalledDependents
  module_function

  # Given an array of kegs, this method finds the installed formulae that
  # `brew autoremove` keeps them for as build dependencies. If there are any,
  # it returns:
  #
  # - the kegs in the passed array that are kept for them
  # - the names of those formulae.
  #
  # If there are none, it returns nil.
  sig { params(kegs: T::Array[Keg]).returns(T.nilable([T::Array[Keg], T::Array[String]])) }
  def find_installed_build_dependents(kegs)
    # An older keg can go while another one stays, unless `opt` points to it.
    last_or_linked_kegs = kegs.select do |keg|
      keg.optlinked? || keg.rack.subdirs.all? { |dir| kegs.include?(Keg.new(dir)) }
    end
    names_by_keg = last_or_linked_kegs.to_h do |keg|
      [keg, keg.to_formula.possible_names]
    rescue FormulaUnavailableError, TapFormulaAmbiguityError, Homebrew::UntrustedTapError, FormulaSpecificationError
      [keg, [keg.name]]
    end
    keg_names = kegs.map(&:name)
    # Don't include build dependencies of formulae that keep none of their kegs.
    remaining_formulae = Formula.installed.reject do |f|
      keg_names.intersect?(f.possible_names) && (f.installed_kegs - kegs).empty?
    end
    build_dependents = build_dependents_by_name(remaining_formulae, Formula.installed, removed_kegs: kegs)
    dependents_by_keg = names_by_keg.transform_values { |names| build_dependents.values_at(*names).flatten.compact }
                                    .reject { |_, dependents| dependents.empty? }
    return if dependents_by_keg.empty?

    [dependents_by_keg.keys, dependents_by_keg.values.flatten.uniq.sort]
  end

  # The names of the runtime dependencies of `formulae` and of the build
  # dependencies in {build_dependents_by_name}.
  sig { params(formulae: T::Array[Formula], installed: T::Array[Formula]).returns(T::Set[String]) }
  def names_of_dependencies_to_keep(formulae, installed)
    build_dependents_by_name(formulae, installed).keys
                                                 .to_set
                                                 .merge(formulae.flat_map(&:installed_runtime_dependency_names))
  end

  # The names of the build dependencies to keep, each with the names of the
  # `formulae` that need it. Build dependencies are kept for {Formula} built
  # from source or without a usable bottle. Those built from source are
  # always kept, as a bottle may not be usable by the next upgrade and they
  # take a while to install again.
  sig {
    params(formulae: T::Array[Formula], installed: T::Array[Formula], removed_kegs: T::Array[Keg])
      .returns(T::Hash[String, T::Array[String]])
  }
  def build_dependents_by_name(formulae, installed, removed_kegs: [])
    dependents = T.let({}, T::Hash[String, T::Array[String]])
    names_by_dependency = T.let({}, T::Hash[String, T::Array[String]])
    built_from_source_names = installed.reject { |f| f.any_installed_keg&.tab&.poured_from_bottle }
                                       .flat_map(&:possible_names)
                                       .to_set
    formulae.each do |formula|
      keg = formula.any_installed_keg
      # Read the install receipt that is left once `removed_kegs` are gone.
      keg = (formula.installed_kegs - removed_kegs).last if keg && removed_kegs.include?(keg)
      tab = keg&.tab
      # Pouring a bottle doesn't use build dependencies
      pours_bottle = tab&.poured_from_bottle && formula.bottled? && formula.pour_bottle?

      formula.deps.select(&:build?).each do |dep|
        next if pours_bottle && built_from_source_names.exclude?(Utils.name_from_full_name(dep.name))

        # Many formulae share a build dependency, so look each one up once.
        dependency_names = names_by_dependency[dep.name] ||= begin
          [dep.to_formula.name]
        rescue TapFormulaAmbiguityError => e
          e.loaders.map(&:name)
        rescue Homebrew::UntrustedTapError, FormulaSpecificationError, FormulaUnavailableError
          dep.formula_name? ? dep.formula_loaders.map(&:name) : []
        end
        dependency_names.each do |dependency_name|
          dependents[dependency_name] = dependents.fetch(dependency_name, []) + [formula.name]
        end
      end
    end
    dependents
  end
end
