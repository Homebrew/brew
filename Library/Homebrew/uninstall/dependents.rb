# typed: strict
# frozen_string_literal: true

module Homebrew
  module Uninstall
    sig {
      params(
        kegs_by_rack:        T::Hash[Pathname, T::Array[Keg]],
        casks:               T::Array[Cask::Cask],
        ignore_dependencies: T::Boolean,
        named_args:          T::Array[String],
        dry_run:             T::Boolean,
      ).void
    }
    def self.handle_unsatisfied_dependents(kegs_by_rack, casks: [], ignore_dependencies: false, named_args: [],
                                           dry_run: false)
      return if ignore_dependencies

      all_kegs = kegs_by_rack.values.flatten(1)
      # A formula that is uninstalled too does not keep the dependencies it declares.
      keg_names = all_kegs.map(&:name)
      remaining_formulae = Formula.installed.reject { |f| keg_names.intersect?(f.possible_names) }
      InstalledDependents.prune_stale_dependencies(remaining_formulae, dry_run:, removed_names: keg_names)
      check_for_dependents!(all_kegs, casks:, named_args:)
    rescue MethodDeprecatedError
      # Silently ignore deprecations when uninstalling.
      nil
    end

    sig { params(kegs: T::Array[Keg], casks: T::Array[Cask::Cask], named_args: T::Array[String]).returns(T::Boolean) }
    def self.check_for_dependents!(kegs, casks: [], named_args: [])
      if (result = InstalledDependents.find_some_installed_dependents(kegs, casks:))
        required_kegs, dependents = result
        keg_names = required_kegs.to_h { |keg| [keg.name, keg.name] }
        commands = InstalledDependents.commands_to_drop_dependencies(keg_names, required_by: dependents)
        DependentsMessage.new(required_kegs, dependents, named_args:, commands:).output
      elsif (result = InstalledDependents.find_installed_build_dependents(kegs))
        DependentsMessage.new(*result, named_args:, build: true).output
      else
        return false
      end
      true
    end
  end
end
