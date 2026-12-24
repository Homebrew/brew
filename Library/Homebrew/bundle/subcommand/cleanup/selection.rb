# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Bundle
      class CleanupSubcommand
        sig { params(global: T::Boolean, file: T.nilable(String)).returns(T::Array[String]) }
        def self.casks_to_uninstall(global: false, file: nil)
          raise ArgumentError, "@dsl is unset!" unless @dsl

          require "bundle/cask"
          Homebrew::Bundle::Cask.cask_names - kept_casks(global:, file:)
        end

        sig { params(global: T::Boolean, file: T.nilable(String)).returns(T::Array[String]) }
        def self.formulae_to_uninstall(global: false, file: nil)
          raise ArgumentError, "@dsl is unset!" unless @dsl

          kept_formulae = self.kept_formulae(global:, file:)

          require "bundle/brew"
          current_formulae = Homebrew::Bundle::Brew.formulae
          current_formulae.reject! do |f|
            Homebrew::Bundle::Brew.formula_in_array?(f[:full_name], kept_formulae)
          end
          current_formulae.map { |f| f[:full_name] }
        end

        sig { params(global: T::Boolean, file: T.nilable(String)).returns(T::Array[String]) }
        private_class_method def self.kept_formulae(global: false, file: nil)
          require "bundle/brew"
          require "bundle/cask"

          @kept_formulae ||= begin
            raise ArgumentError, "dsl is unset!" unless @dsl

            kept_formulae = @dsl.entries.select { |e| e.type == :brew }.map(&:name)
            kept_formulae += Homebrew::Bundle::Cask.formula_dependencies(kept_casks)
            kept_formulae.map! do |f|
              Homebrew::Bundle::Brew.formula_aliases.fetch(
                f,
                Homebrew::Bundle::Brew.formula_oldnames.fetch(f, f),
              )
            end
            # Keep the installed package managers of Brewfile extension entries, as these entries need them.
            entry_types = @dsl.entries.map(&:type)
            package_managers = Homebrew::Bundle.extensions.filter_map do |extension|
              extension.package_manager_name if entry_types.include?(extension.type)
            end
            kept_formulae += Homebrew::Bundle::Brew.formulae.filter_map do |f|
              f[:full_name] if package_managers.include?(f[:name])
            end

            # Keep formulae with keepme references and what `brew autoremove` keeps
            # for them and the Brewfile, as `brew uninstall` refuses to remove it.
            installed = Homebrew::Bundle::Brew.formulae.map do |f|
              Formulary.resolve(f[:full_name])
            rescue FormulaUnavailableError
              # A formula that was deleted from its tap is loaded from its keg.
              Formulary.from_rack(HOMEBREW_CELLAR/f[:name])
            end
            removable = installed.reject do |f|
              Homebrew::Bundle::Brew.formula_in_array?(f.full_name, kept_formulae) ||
                f.installed_kegs.any? { |keg| keg.keepme_refs.present? }
            end
            kept_formulae +
              (installed - InstalledDependents.formulae_safe_to_remove(removable, installed)).map(&:full_name)
          end
        end

        sig { params(global: T::Boolean, file: T.nilable(String)).returns(T::Array[String]) }
        private_class_method def self.kept_casks(global: false, file: nil)
          return @kept_casks if @kept_casks
          raise ArgumentError, "dsl is unset!" unless @dsl

          casks = @dsl.entries.select { |e| e.type == :cask }.map(&:name)
          @kept_casks = Homebrew::Bundle::Cask.casks_with_dependencies(casks)
        end

        IGNORED_TAPS = %w[homebrew/core].freeze

        sig { params(global: T::Boolean, file: T.nilable(String)).returns(T::Array[String]) }
        def self.taps_to_untap(global: false, file: nil)
          raise ArgumentError, "@dsl is unset!" unless @dsl

          require "bundle/tap"

          kept_formulae = self.kept_formulae(global:, file:).filter_map { lookup_formula(it) }
          kept_taps = @dsl.entries.select { |e| e.type == :tap }.map(&:name)
          kept_taps += @dsl.entries.filter_map do |entry|
            case entry.type
            when :brew
              Utils.tap_from_full_name(entry.name)
            when :cask
              full_name = entry.options.fetch(:full_name, entry.name)
              Utils.tap_from_full_name(T.cast(full_name, String))
            end
          end
          kept_taps += kept_formulae.filter_map(&:tap).map(&:name)
          kept_casks = self.kept_casks(global:, file:)
          kept_taps += Homebrew::Bundle::Cask.casks.filter_map do |cask|
            cask.tap&.name if kept_casks.include?(cask.token)
          end
          current_taps = Homebrew::Bundle::Tap.tap_names
          current_taps - kept_taps - IGNORED_TAPS
        end

        sig { params(formula: String).returns(T.nilable(Formula)) }
        private_class_method def self.lookup_formula(formula)
          Formulary.factory(formula)
        rescue FormulaUnavailableError
          # ignore these as an unavailable formula implies there is no tap to worry about
          nil
        end
      end
    end
  end
end
