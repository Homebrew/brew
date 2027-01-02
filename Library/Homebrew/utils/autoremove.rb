# typed: strict
# frozen_string_literal: true

require "installed_dependents"

module Utils
  # Helper function for finding autoremovable formulae.
  #
  # @private
  module Autoremove
    # Remove unused dependencies in layers. Formulae needed by a cask
    # stay in each pass so they keep their own runtime and build dependencies.
    # @private
    sig { params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask]).returns(T::Array[Formula]) }
    def self.removable_formulae(formulae, casks)
      cask_dependencies = InstalledDependents.cask_formula_dependencies(casks).to_set do |name|
        Utils.name_from_full_name(name)
      end
      removable = []
      loop do
        unused = formulae_with_no_formula_dependents(formulae).select do |f|
          f.any_installed_keg&.tab&.installed_as_dependency? && !cask_dependencies.intersect?(f.possible_names)
        end
        break if unused.empty?

        removable.concat(unused)
        formulae -= unused
      end
      removable
    end

    # An array of all installed {Formula} that aren't dependencies to keep.
    # @private
    sig { params(formulae: T::Array[Formula]).returns(T::Array[Formula]) }
    def self.formulae_with_no_formula_dependents(formulae)
      names_to_keep = InstalledDependents.names_of_dependencies_to_keep(formulae, formulae)
      formulae.reject { |f| names_to_keep.intersect?(f.possible_names) }
    end
  end
end
