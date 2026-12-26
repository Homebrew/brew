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

        installed_tap_formulae, installed_tap_casks = if Homebrew::EnvConfig.no_install_from_api? ||
                                                         (!tap.core_tap? && !tap.core_cask_tap?)
          [installed_formulae_for(tap:), installed_casks_for(tap:)]
        else
          [{}, []]
        end

        if installed_tap_formulae.blank? && installed_tap_casks.blank?
          tap.uninstall manual: true
          return
        end

        installed_formulae_names = installed_tap_formulae.keys
        installed_cask_names = installed_tap_casks.map(&:full_name)
        installed_package_types = if installed_formulae_names.empty?
          "casks"
        elsif installed_cask_names.empty?
          "formulae"
        else
          "formulae and casks"
        end
        named_args = installed_formulae_names + installed_cask_names
        installed_names = named_args.join("\n")
        if Homebrew::EnvConfig.developer? && !args.force?
          opoo <<~EOS
            Untapping #{tap} even though it contains the following installed #{installed_package_types}:
            #{installed_names}
          EOS
        else
          unless args.force?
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
              return
            end
          end

          kegs_by_rack = installed_tap_formulae.values.flatten(1).group_by(&:rack)

          Cask::Uninstall.check_dependent_casks(*installed_tap_casks, named_args:)
          return if Homebrew.failed?

          Formulary.with_context(tolerate_formula_load_errors: true) do
            Uninstall.uninstall_kegs(kegs_by_rack, casks: installed_tap_casks, force: args.force?, named_args:)
          end
          return if Homebrew.failed?

          begin
            Cask::Uninstall.uninstall_casks(*installed_tap_casks, force: args.force?)
          rescue
            ofail $ERROR_INFO
            return
          end

          if installed_formulae_for(tap:).present? || installed_casks_for(tap:).present?
            ofail "Failed to fully uninstall #{installed_package_types} from #{tap}"
            return
          end
        end

        tap.uninstall manual: true
      end
    end

    require_relative "untap/installed"
  end
end
