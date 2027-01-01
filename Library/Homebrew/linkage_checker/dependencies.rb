# typed: strict
# frozen_string_literal: true

class LinkageChecker
  private

  sig {
    returns(T.nilable([T::Array[String], T::Array[String], T::Array[String],
                       T::Array[String], T::Array[String], T::Array[String]]))
  }
  def check_formula_deps
    formula = self.formula
    return if formula.nil?

    declared_deps = declared_runtime_dependencies(formula)

    declared_deps_full_names = declared_deps.map(&:name)
    declared_deps_names = dependency_names(declared_deps_full_names)

    # Get dependencies marked with :no_linkage
    no_linkage_deps_full_names = declared_deps.select(&:no_linkage?).map(&:name)
    no_linkage_deps_names = dependency_names(no_linkage_deps_full_names)

    recursive_deps = formula.runtime_formula_dependencies(undeclared:        false,
                                                          stop_at_untrusted: @stop_at_untrusted)
                            .map(&:name)

    indirect_deps = []
    undeclared_deps = []
    unexpected_linkage_deps = []
    @brewed_dylibs.each_key do |full_name|
      name = Utils.name_from_full_name(full_name)
      next if name == formula.name

      # Check if this is a no_linkage dependency with unexpected linkage
      if no_linkage_deps_names.include?(name)
        unexpected_linkage_deps << full_name
        next
      end

      if recursive_deps.include?(name)
        indirect_deps << full_name unless declared_deps_names.include?(name)
      else
        undeclared_deps << full_name
      end
    end

    sort_by_formula_full_name!(indirect_deps)
    sort_by_formula_full_name!(undeclared_deps)
    sort_by_formula_full_name!(unexpected_linkage_deps)

    unnecessary_deps = unlinked_dependencies(declared_deps_full_names, no_linkage_deps_full_names)

    missing_deps = @broken_deps.values.flatten.map { |d| dylib_to_dep(d) }
    unnecessary_deps -= missing_deps

    [indirect_deps, undeclared_deps,
     unnecessary_deps, conflicting_versions, no_linkage_deps_full_names, unexpected_linkage_deps]
  end

  sig { params(formula: Formula).returns(T::Array[Dependency]) }
  def declared_runtime_dependencies(formula)
    formula.deps.reject do |dep|
      next true if dep.build? || dep.test?

      (dep.optional? || dep.recommended?) && formula.build.without?(dep)
    end
  end

  sig { params(full_names: T::Array[String]).returns(T::Array[String]) }
  def dependency_names(full_names)
    full_names.map { |dep| Utils.name_from_full_name(dep) }
  end

  sig { returns(T::Array[String]) }
  def conflicting_versions
    version_hash = {}
    version_conflict_deps = Set.new
    @brewed_dylibs.each_key do |l|
      name = Utils.name_from_full_name(l)
      unversioned_name, = name.split("@")
      version_hash[unversioned_name] ||= Set.new
      version_hash[unversioned_name] << name
      next if version_hash[unversioned_name].length < 2

      version_conflict_deps += version_hash[unversioned_name]
    end
    version_conflict_deps.to_a
  end

  sig {
    params(declared_deps_full_names: T::Array[String], no_linkage_deps_full_names: T::Array[String])
      .returns(T::Array[String])
  }
  def unlinked_dependencies(declared_deps_full_names, no_linkage_deps_full_names)
    linked_names = @brewed_dylibs.keys.to_set { |name| Utils.name_from_full_name(name) }
    unnecessary_deps = declared_deps_full_names.reject do |full_name|
      next true if @stop_at_untrusted && Dependency.new(full_name).untrusted?

      dependency_formula = begin
        Formula[full_name]
      rescue Homebrew::UntrustedTapError
        raise unless @stop_at_untrusted

        next true
      end
      next true if dependency_formula.bin.directory?

      name = Utils.name_from_full_name(full_name)
      linked_names.include?(name)
    end

    # Remove no_linkage dependencies from unnecessary_deps since they're expected not to have linkage
    unnecessary_deps - no_linkage_deps_full_names
  end

  sig { params(keg: Keg).returns(T.nilable(Formula)) }
  def resolve_formula(keg)
    Formulary.current_from_keg(keg)
  rescue FormulaUnavailableError
    opoo "Formula unavailable: #{keg.name}"
    nil
  end
end
