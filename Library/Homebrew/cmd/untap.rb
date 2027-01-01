# typed: strict
# frozen_string_literal: true

require "English"
require "abstract_command"
require "ask"
require "cask/uninstall"
require "uninstall"
require "utils"

module Homebrew
  module Cmd
    class Untap < AbstractCommand
      cmd_args do
        description <<~EOS
          Remove a tapped formula repository.
        EOS
        switch "-f", "--force",
               description: "Uninstall all formulae and casks from this tap with `--force` before untapping."

        named_args :tap, min: 1
      end

      sig { override.void }
      def run
        taps = begin
          args.named.to_installed_taps
        rescue Tap::InvalidNameError => e
          odie e.message
        end

        taps.each { |tap| untap(tap) }
      end

      sig { params(tap: Tap).void }
      def untap(tap)
        if tap.core_tap? && Homebrew::EnvConfig.no_install_from_api?
          ofail "Cannot untap #{tap} while `HOMEBREW_NO_INSTALL_FROM_API` is set."
          return
        end

        installed_tap_formulae, installed_tap_casks = Formulary.with_context(metadata_only: true) do
          installed_tap_packages(tap)
        end

        named_args = installed_tap_formulae.keys + installed_tap_casks.map(&:full_name)
        if named_args.empty?
          tap.uninstall manual: true
          return
        end

        installed_package_types = []
        installed_package_types << "formulae" if installed_tap_formulae.present?
        installed_package_types << "casks" if installed_tap_casks.present?
        installed_package_types = installed_package_types.join(" and ")
        installed_names = named_args.join("\n")
        if Homebrew::EnvConfig.developer? && !args.force?
          opoo <<~EOS
            Untapping #{tap} even though it contains the following installed #{installed_package_types}:
            #{installed_names}
          EOS
        else
          return if !args.force? && !confirm_uninstall?(tap, installed_package_types, installed_names)

          return unless uninstall_tap_packages?(tap, installed_tap_formulae, installed_tap_casks, named_args,
                                                installed_package_types)
        end

        tap.uninstall manual: true
      end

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
          rescue Homebrew::UntrustedTapError, Cask::CaskUnreadableError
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

      sig {
        params(tap: Tap, installed_tap_formulae: T::Hash[String, T::Array[Keg]],
               installed_tap_casks: T::Array[Cask::Cask], named_args: T::Array[String],
               installed_package_types: String)
          .returns(T::Boolean)
      }
      def uninstall_tap_packages?(tap, installed_tap_formulae, installed_tap_casks, named_args,
                                  installed_package_types)
        kegs_by_rack = installed_tap_formulae.values.flatten(1).group_by(&:rack)

        Cask::Uninstall.check_dependent_casks(*installed_tap_casks, named_args:)
        return false if Homebrew.failed?

        Formulary.with_context(tolerate_formula_load_errors: true) do
          Uninstall.uninstall_kegs(kegs_by_rack, casks: installed_tap_casks, force: args.force?, named_args:)
        end
        return false if Homebrew.failed?

        begin
          Cask::Uninstall.uninstall_casks(*installed_tap_casks, force: args.force?)
        rescue
          ofail $ERROR_INFO
          return false
        end

        if installed_formulae_for(tap:).present? || installed_casks_for(tap:).present?
          ofail "Failed to fully uninstall #{installed_package_types} from #{tap}"
          return false
        end

        true
      end

      sig { params(tap: Tap).returns([T::Hash[String, T::Array[Keg]], T::Array[Cask::Cask]]) }
      def installed_tap_packages(tap)
        return [{}, []] if !Homebrew::EnvConfig.no_install_from_api? && (tap.core_tap? || tap.core_cask_tap?)

        [installed_formulae_for(tap:), installed_casks_for(tap:)]
      end

      sig { params(tap: Tap, installed_package_types: String, installed_names: String).returns(T::Boolean) }
      def confirm_uninstall?(tap, installed_package_types, installed_names)
        ohai "Would untap #{tap} after uninstalling the following #{installed_package_types}:"
        puts installed_names
        confirmed = begin
          Homebrew::Ask.confirm?(action: "changes")
        rescue SystemExit
          false
        end
        unless confirmed
          ofail <<~EOS
            Refusing to untap #{tap} because it contains the following installed #{installed_package_types}:
            #{installed_names}
          EOS
          return false
        end
        true
      end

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
