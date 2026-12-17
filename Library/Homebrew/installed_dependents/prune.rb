# typed: strict
# frozen_string_literal: true

module InstalledDependents
  module_function

  # Filters out the dependencies of everything that stays installed, including
  # earlier removal candidates.
  sig { params(removable: T::Array[Formula], installed: T::Array[Formula]).returns(T::Array[Formula]) }
  def formulae_safe_to_remove(removable, installed)
    # Each pass keeps at least one more formula or is the last one.
    removable.length.times do
      names_to_keep = names_of_dependencies_to_keep(installed - removable, installed)
      still_removable = removable.reject { |f| names_to_keep.intersect?(f.possible_names) }
      break if still_removable.length == removable.length

      removable = still_removable
    end
    removable
  end

  # Return upgrade commands that free dependencies. `dependency_names` maps possible names to full names.
  # For uninstall, every dependent in `required_by` must drop all its targets.
  sig {
    params(dependency_names: T::Hash[String, String], formulae: T::Array[Formula],
           required_by: T.nilable(T::Array[String]))
      .returns(T::Array[String])
  }
  def commands_to_drop_dependencies(dependency_names, formulae = Formula.installed, required_by: nil)
    kept_dependencies = T.let([], T::Array[String])
    droppers = T.let([], T::Array[[Formula, T::Array[String]]])
    full_names = ->(deps) { deps.filter_map { |dep| dependency_names[Utils.name_from_full_name(dep.name)] } }

    formulae.each do |dependent|
      next if required_by&.exclude?(dependent.name)

      installed_dependency_names = full_names.call(dependent.runtime_dependencies(stop_at_untrusted: true))
      next if installed_dependency_names.empty?

      # Unlike `runtime_dependencies`, this raises when a dependency cannot be loaded.
      declared_dependencies = dependent.recursive_dependencies do |formula, dep|
        next Dependable::PRUNE if dep.build? || dep.test?
        next if dep.required? || !formula.is_a?(Formula)

        # Upgrades carry both inherited and installed options into the current formula.
        used_options = formula.build.used_options | Tab.for_formula(formula).used_options
        Dependable::PRUNE if BuildOptions.new(used_options, formula.options).without?(dep)
      end
      declared_dependency_names = full_names.call(declared_dependencies)
      dropped = installed_dependency_names - declared_dependency_names
      if dropped.any? && dependent.outdated? && !dependent.disabled?
        droppers << [dependent, dropped]
      else
        kept_dependencies.concat(dropped)
      end
      kept_dependencies.concat(declared_dependency_names)
    rescue FormulaUnavailableError, TapFormulaAmbiguityError, FormulaSpecificationError, Homebrew::UntrustedTapError
      # Its latest dependencies cannot be read, so this dependent keeps what its receipt lists.
      kept_dependencies.concat(installed_dependency_names.to_a)
    end

    # Casks and dependents that list a target under an alias can also block uninstall.
    return [] if required_by && (kept_dependencies.any? || droppers.size != required_by.size)

    # A command only helps when no other dependent keeps requiring what it drops.
    outdated = droppers.filter_map { |dependent, dropped| dependent if (dropped - kept_dependencies).any? }
    {
      "unpin"   => outdated.select(&:pinned?),
      "upgrade" => outdated,
    }.filter_map do |command, dependents|
      ["brew", command, *dependents.map(&:full_name).uniq.sort].join(" ") if dependents.any?
    end
  end

  # Remove installed dependencies that a fresh receipt for the same keg would omit.
  # Check explicit uninstall targets even when another formula still requires them.
  sig { params(formulae: T::Array[Formula], dry_run: T::Boolean, removed_names: T::Array[String]).void }
  def prune_stale_dependencies(formulae, dry_run: false, removed_names: [])
    declared_names = formulae.to_h { |f| [f.name, f.deps.map { |dep| Utils.name_from_full_name(dep.name) }] }
    declared_somewhere = Set.new
    receipt_name = ->(dep) { Utils.name_from_full_name(dep["full_name"]) if dep.is_a?(Hash) && dep["full_name"] }
    candidates = formulae.filter_map do |dependent|
      next unless (keg = dependent.any_installed_keg)
      next unless (tab_dependencies = keg.runtime_dependencies)

      tab_names = tab_dependencies.filter_map(&receipt_name)
      # The dependent or one of its dependencies declares nearly every dependency.
      declared = declared_names.values_at(dependent.name, *tab_names).flatten
      declared_somewhere.merge(tab_names & declared)
      undeclared = tab_names - declared
      [dependent, keg, tab_dependencies, undeclared] if undeclared.any?
    end
    return if candidates.empty?

    declared_somewhere.subtract(removed_names)
    # A receipt can list a formula under the name it had before it was renamed.
    possible_names = T.let({}, T::Hash[String, T::Array[String]])
    current_names = ->(deps) { deps.flat_map { |dep| possible_names[dep.name] ||= dep.to_formula.possible_names } }
    pruned = T.let(false, T::Boolean)
    opt_links_by_rack = T.let(nil, T.nilable(T::Hash[Pathname, T::Array[Pathname]]))

    # Share the linkage cache across kegs that need checking.
    CacheStoreDatabase.use(:linkage) do
      candidates.each do |dependent, keg, tab_dependencies, undeclared|
        stale_names = undeclared.reject { |name| declared_somewhere.include?(name) }
                                .select { |name| (HOMEBREW_PREFIX/"opt"/name).directory? }
        next if stale_names.empty? || keg.version != dependent.pkg_version
        # An alias may have moved on to another formula while the keg still uses the one in the receipt.
        next if dependent.deps.any? { |dep| dep.to_formula.name != Utils.name_from_full_name(dep.name) }

        stale_names -= current_names.call(dependent.recursive_dependencies)
        next if stale_names.empty?

        # A receipt also lists what the keg links to, whether or not a formula declares it.
        stale_names -= current_names.call(dependent.runtime_dependencies(read_from_tab: false))
        next if stale_names.empty?

        stale_names.reject! do |name|
          rack = (HOMEBREW_PREFIX/"opt"/name).realpath.parent
          opt_links_by_rack ||= (HOMEBREW_PREFIX/"opt").children.select(&:directory?).group_by { it.realpath.parent }
          directories = [HOMEBREW_CELLAR/rack.basename, *opt_links_by_rack.fetch(rack, [])]
          paths_one_per_line = directories.map { |directory| "#{directory}/" }.join("\n")
          keg.find.any? { |file| file.symlink? && file.exist? && file.realpath.to_s.start_with?("#{rack}/") } ||
            keg.files_matching_by_inode(paths_one_per_line).any?
        end
        next if stale_names.empty?

        tab = keg.tab
        tab.runtime_dependencies = tab_dependencies.delete_if { |dep| stale_names.include?(receipt_name.call(dep)) }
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
end
