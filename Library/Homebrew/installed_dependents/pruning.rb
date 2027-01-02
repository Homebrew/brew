# typed: strict
# frozen_string_literal: true

module InstalledDependents
  # Remove installed dependencies that a fresh receipt for the same keg would omit.
  # Check explicit uninstall targets even when another formula still requires them.
  sig { params(formulae: T::Array[Formula], dry_run: T::Boolean, removed_names: T::Array[String]).void }
  def self.prune_stale_dependencies(formulae, dry_run: false, removed_names: [])
    declared_names = formulae.to_h { |f| [f.name, f.deps.map { |dep| Utils.name_from_full_name(dep.name) }] }
    declared_somewhere = Set.new
    candidates = stale_dependency_candidates(formulae, declared_names, declared_somewhere)
    return if candidates.empty?

    declared_somewhere.subtract(removed_names)
    # A receipt can list a formula under the name it had before it was renamed.
    possible_names = T.let({}, T::Hash[String, T::Array[String]])
    pruned = T.let(false, T::Boolean)
    opt_links_by_rack = T.let(nil, T.nilable(T::Hash[Pathname, T::Array[Pathname]]))

    # Share the linkage cache across kegs that need checking.
    CacheStoreDatabase.use(:linkage) do
      candidates.each do |dependent, keg, tab_dependencies, undeclared|
        stale_names = potentially_stale_names(dependent, keg, undeclared, declared_somewhere, possible_names)
        stale_names.reject! do |name|
          rack = (HOMEBREW_PREFIX/"opt"/name).realpath.parent
          opt_links_by_rack ||= (HOMEBREW_PREFIX/"opt").children.select(&:directory?).group_by { it.realpath.parent }
          references_rack?(keg, rack, opt_links_by_rack.fetch(rack, []))
        end
        next if stale_names.empty?

        tab = keg.tab
        tab.runtime_dependencies = tab_dependencies.delete_if do |dep|
          stale_names.include?(receipt_dependency_name(dep))
        end
        tab.write unless dry_run
        pruned = true
      rescue FormulaUnavailableError, TapFormulaAmbiguityError, FormulaSpecificationError, Homebrew::UntrustedTapError,
             Errno::ENOENT
        # The dependency tree or a link another process removed cannot be read, so the receipt stays as it is.
        next
      end
    end
    Formula.clear_cache if pruned
  end

  sig {
    params(formulae: T::Array[Formula], declared_names: T::Hash[String, T::Array[String]],
           declared_somewhere: T::Set[String])
      .returns(T::Array[[Formula, Keg, T::Array[T::Hash[String, T.untyped]], T::Array[String]]])
  }
  private_class_method def self.stale_dependency_candidates(formulae, declared_names, declared_somewhere)
    formulae.filter_map do |dependent|
      next unless (keg = dependent.any_installed_keg)
      next unless (tab_dependencies = keg.runtime_dependencies)

      tab_names = tab_dependencies.filter_map { |dep| receipt_dependency_name(dep) }
      # The dependent or one of its dependencies declares nearly every dependency.
      declared = declared_names.values_at(dependent.name, *tab_names).flatten
      declared_somewhere.merge(tab_names & declared)
      undeclared = tab_names - declared
      [dependent, keg, tab_dependencies, undeclared] if undeclared.any?
    end
  end

  sig { params(dep: Object).returns(T.nilable(String)) }
  private_class_method def self.receipt_dependency_name(dep)
    Utils.name_from_full_name(dep["full_name"]) if dep.is_a?(Hash) && dep["full_name"]
  end

  sig {
    params(dependent: Formula, keg: Keg, undeclared: T::Array[String], declared_somewhere: T::Set[String],
           possible_names: T::Hash[String, T::Array[String]]).returns(T::Array[String])
  }
  def self.potentially_stale_names(dependent, keg, undeclared, declared_somewhere, possible_names)
    stale_names = undeclared.reject { |name| declared_somewhere.include?(name) }
                            .select { |name| (HOMEBREW_PREFIX/"opt"/name).directory? }
    return [] if stale_names.empty? || keg.version != dependent.pkg_version
    # An alias may have moved on to another formula while the keg still uses the one in the receipt.
    return [] if dependent.deps.any? { |dep| dep.to_formula.name != Utils.name_from_full_name(dep.name) }

    current_names = ->(deps) { deps.flat_map { |dep| possible_names[dep.name] ||= dep.to_formula.possible_names } }
    stale_names -= current_names.call(dependent.recursive_dependencies)
    return [] if stale_names.empty?

    # A receipt also lists what the keg links to, whether or not a formula declares it.
    stale_names - current_names.call(dependent.runtime_dependencies(read_from_tab: false))
  end
  private_class_method :potentially_stale_names

  sig { params(keg: Keg, rack: Pathname, opt_links: T::Array[Pathname]).returns(T::Boolean) }
  def self.references_rack?(keg, rack, opt_links)
    directories = [HOMEBREW_CELLAR/rack.basename, *opt_links]
    paths_one_per_line = directories.map { |directory| "#{directory}/" }.join("\n")
    keg.find.any? { |file| file.symlink? && file.exist? && file.realpath.to_s.start_with?("#{rack}/") } ||
      keg.files_matching_by_inode(paths_one_per_line).any?
  end
end
