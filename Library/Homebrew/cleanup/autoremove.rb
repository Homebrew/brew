# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    # The formulae that {.autoremove} removes.
    sig {
      params(
        dry_run:       T::Boolean,
        removed_kegs:  T::Array[Keg],
        removed_casks: T::Array[Cask::Cask],
      ).returns(T::Array[Formula])
    }
    def self.autoremovable_formulae(dry_run: false, removed_kegs: [], removed_casks: [])
      require "utils/autoremove"
      require "cask/caskroom"

      # If this runs after install, uninstall, reinstall or upgrade,
      # the cache of installed formulae may no longer be valid.
      Formula.clear_cache unless dry_run

      installed_formulae = Formula.installed
      unless removed_kegs.empty?
        installed_formulae = installed_formulae.reject do |formula|
          formula.installed_kegs.all? { |keg| removed_kegs.include?(keg) }
        end
      end
      InstalledDependents.prune_stale_dependencies(installed_formulae, dry_run:)

      formulae = installed_formulae
      # Remove formulae listed in HOMEBREW_NO_CLEANUP_FORMULAE and their dependencies.
      if Homebrew::EnvConfig.no_cleanup_formulae.present?
        formulae -= formulae.select { skip_clean_formula?(it) }
                            .flat_map { |f| [f, *f.installed_runtime_formula_dependencies] }
      end
      casks = Cask::Caskroom.casks
      if removed_casks.present?
        casks = casks.reject do |cask|
          removed_casks.any? { |removed_cask| removed_cask.token == cask.token }
        end
      end

      removable_formulae = Utils::Autoremove.removable_formulae(formulae, casks)
      if (candidate_kegs = removable_formulae.filter_map(&:any_installed_keg).presence) &&
         (required_kegs, = InstalledDependents.find_some_installed_dependents(candidate_kegs,
                                                                              casks:    removed_casks,
                                                                              formulae: installed_formulae))
        removable_formulae.reject! { |formula| required_kegs.include?(formula.any_installed_keg) }
      end
      # Uninstalling skips pinned formulae, so they stay and keep their dependencies.
      InstalledDependents.formulae_safe_to_remove(removable_formulae.reject(&:pinned?), installed_formulae)
    end

    sig {
      params(
        dry_run:       T::Boolean,
        removed_kegs:  T::Array[Keg],
        removed_casks: T::Array[Cask::Cask],
      ).void
    }
    def self.autoremove(dry_run: false, removed_kegs: [], removed_casks: [])
      removable_formulae = autoremovable_formulae(dry_run:, removed_kegs:, removed_casks:)
      return if removable_formulae.blank?

      formulae_names = removable_formulae.map(&:full_name).sort

      verb = dry_run ? "Would autoremove" : "Autoremoving"
      oh1 "#{verb} #{formulae_names.count} unneeded #{Utils.pluralize("formula", formulae_names.count)}:"
      puts formulae_names.join("\n")
      return if dry_run

      require "uninstall"

      # Dependencies that only an older version needs are removed too, so remove
      # every version from its tap that is known not to be installed on request,
      # including those under an old name or an alias.
      kegs = removable_formulae.flat_map do |formula|
        formula.installed_kegs(from_tap: true).sort_by(&:scheme_and_version)
      end
      kegs_by_rack = kegs.select { |keg| keg.tab.installed_as_dependency? }.group_by(&:rack)
      uninstalled_kegs = Uninstall.uninstall_kegs(kegs_by_rack)

      # The installed formula cache will be invalid after uninstalling.
      Formula.clear_cache
      return if uninstalled_kegs.blank? || Homebrew::EnvConfig.no_env_hints?

      puts "Software built outside Homebrew may have used these formulae."
      puts "To restore one and protect it from autoremoval, run `brew install <formula>`."
      puts "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`)."
    end
  end
end
