# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Untap
      # Installed kegs for formulae currently available in a tap, keyed by formula full name.
      sig { params(tap: Tap).returns(T::Hash[String, T::Array[Keg]]) }
      def installed_formulae_for(tap:)
        tap.formula_names.filter_map do |formula_name|
          name = Utils.name_from_full_name(formula_name)
          possible_names = [name, *tap.formula_reverse_renames.fetch(name, [])]
          next unless possible_names.any? { |possible_name| installed_formulae_names.include?(possible_name) }

          possible_names.concat(tap.alias_reverse_table.fetch(formula_name, []),
                                Tap.tap_migration_oldnames(tap, name))
          kegs = Utils::Path.formula_installed_prefixes(possible_names).filter_map do |path|
            Keg.new(path) if Tab.for_keg(path).tap == tap
          end
          [formula_name, kegs] if kegs.present?
        end.to_h
      end

      # All installed casks currently available in a tap by cask full name.
      sig { params(tap: Tap).returns(T::Array[Cask::Cask]) }
      def installed_casks_for(tap:)
        require "cask/cask_loader"
        tap.cask_tokens.filter_map do |cask_token|
          token = Utils.name_from_full_name(cask_token)
          next unless installed_cask_tokens.include?(token)

          next if Cask::CaskLoader.load_installed_tab(token).tap != tap

          cask = begin
            Cask::CaskLoader.load(cask_token)
          rescue Homebrew::UntrustedTapError
            next unless (installed_version = Cask::Caskroom.cask_installed_version(token))

            # The uninstaller reads the recorded artifacts after confirmation.
            Cask::Cask.new(token, tap:) { version installed_version }
          rescue Cask::CaskUnavailableError, MethodDeprecatedError
            # Don't blow up because of a single unavailable cask or a deprecated method.
            next
          end

          cask if cask.installed? && cask.tab.tap == tap
        end
      end

      private

      sig { returns(T::Set[String]) }
      def installed_formulae_names
        @installed_formulae_names ||= T.let(Formula.installed_formula_names.to_set.freeze, T.nilable(T::Set[String]))
      end

      sig { returns(T::Set[String]) }
      def installed_cask_tokens
        @installed_cask_tokens ||= T.let(Cask::Caskroom.tokens.to_set.freeze, T.nilable(T::Set[String]))
      end
    end
  end
end
