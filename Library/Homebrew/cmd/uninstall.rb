# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "keg"
require "formula"
require "diagnostic"
require "migrator"
require "cask/cask_loader"
require "cask/exceptions"
require "cask/installer"
require "cask/uninstall"
require "uninstall"
require "trust"

module Homebrew
  module Cmd
    class UninstallCmd < AbstractCommand
      cmd_args do
        description <<~EOS
          Uninstall a <formula> or <cask>.
        EOS
        switch "-f", "--force",
               description: "Delete all installed versions of <formula>. Uninstall even if <cask> is not " \
                            "installed, overwrite existing files and ignore errors when removing files."
        switch "-n", "--dry-run",
               description: "Show what would be uninstalled and autoremoved without removing anything."
        switch "--zap",
               description: "Remove all files associated with a <cask>. " \
                            "*May remove files which are shared between applications.*"
        switch "--ignore-dependencies",
               description: "Don't fail uninstall, even if <formula> is a dependency of any installed " \
                            "formulae."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."

        conflicts "--formula", "--cask"
        conflicts "--formula", "--zap"

        named_args [:installed_formula, :installed_cask], min: 1
      end

      sig { override.void }
      def run
        method = args.force? ? :kegs : :default_kegs
        results = args.named.to_formulae_and_casks_and_unavailable(method:)

        unavailable_errors = T.let([], T::Array[T.any(FormulaOrCaskUnavailableError, NoSuchKegError)])
        all_kegs = T.let([], T::Array[Keg])
        casks = T.let([], T::Array[Cask::Cask])
        trusted_items_to_remove = T.let([], T::Array[[Symbol, String]])

        results.each do |item|
          case item
          when FormulaOrCaskUnavailableError, NoSuchKegError
            unavailable_errors << item
          when Cask::Cask
            casks << item
            trusted_items_to_remove << [:cask, item.full_name]
          when Keg, Array
            Array(item).each do |keg|
              all_kegs << keg
              tap = keg.tab.tap
              trusted_items_to_remove << [:formula, "#{tap.name}/#{keg.name}"] if tap
            end
          end
        end

        return if [all_kegs, casks, unavailable_errors].all?(&:empty?)

        Cask::Uninstall.check_dependent_casks(*casks, named_args: args.named) unless args.ignore_dependencies?

        dry_run = args.dry_run?
        kegs_to_uninstall = Uninstall.uninstall_kegs(
          all_kegs.group_by(&:rack),
          casks:,
          force:               args.force?,
          ignore_dependencies: args.ignore_dependencies?,
          named_args:          args.named,
          dry_run:,
        )
        if dry_run
          return if kegs_to_uninstall.nil?
        elsif Homebrew.failed?
          return
        end

        casks_to_uninstall = uninstall_casks(casks, dry_run:)

        # Pinned packages are skipped without stopping the others or autoremove,
        # which removes nothing once `Homebrew.failed` is set.
        skipped = (all_kegs - kegs_to_uninstall.to_a) + (casks - casks_to_uninstall)

        if dry_run
          preview_autoremove(kegs_to_uninstall, casks_to_uninstall)
        else
          untrust_packages(trusted_items_to_remove)

          autoremove
        end

        Homebrew.failed = true if skipped.any?
        unavailable_errors.each { |e| ofail e } unless args.force?
      end

      private

      sig { params(kegs_to_uninstall: T::Array[Keg], casks_to_uninstall: T::Array[Cask::Cask]).void }
      def preview_autoremove(kegs_to_uninstall, casks_to_uninstall)
        if (kegs_to_uninstall.blank? && casks_to_uninstall.blank?) || Homebrew::EnvConfig.no_autoremove?
          return
        end

        require "cleanup"
        Cleanup.autoremove(dry_run: true, removed_kegs: kegs_to_uninstall, removed_casks: casks_to_uninstall)
      end

      sig { void }
      def autoremove
        if ENV["HOMEBREW_AUTOREMOVE"].present?
          opoo "Homebrew removes unused dependencies by default. You can unset `HOMEBREW_AUTOREMOVE`.\n" \
               "To keep unused dependencies, set `HOMEBREW_NO_AUTOREMOVE=1`."
        end
        return if Homebrew::EnvConfig.no_autoremove?

        require "cleanup"
        Cleanup.autoremove
      end

      sig { params(casks: T::Array[Cask::Cask], dry_run: T::Boolean).returns(T::Array[Cask::Cask]) }
      def uninstall_casks(casks, dry_run:)
        casks_to_uninstall = T.let([], T::Array[Cask::Cask])
        begin
          if args.zap?
            zap_casks(casks, casks_to_uninstall, dry_run:)
          else
            casks_to_uninstall = Cask::Uninstall.uninstall_casks(
              *casks,
              verbose: args.verbose?,
              force:   args.force?,
              dry_run:,
            )
          end
        rescue => e
          ofail e
        end
        casks_to_uninstall.to_a
      end

      sig { params(trusted_items_to_remove: T::Array[[Symbol, String]]).void }
      def untrust_packages(trusted_items_to_remove)
        trusted_items_to_remove.uniq.each do |type, name|
          next unless (tap_name = Utils.tap_from_full_name(name))
          next if Homebrew::Trust.trusted?(:tap, tap_name)

          Homebrew::Trust.untrust!(type, name)
        end
      end

      sig { params(casks: T::Array[Cask::Cask], casks_to_uninstall: T::Array[Cask::Cask], dry_run: T::Boolean).void }
      def zap_casks(casks, casks_to_uninstall, dry_run:)
        caught_exceptions = []

        casks.each do |cask|
          odebug "Zapping Cask #{cask}"

          raise Cask::CaskNotInstalledError, cask if !cask.installed? && !args.force?

          next unless Cask::Uninstall.unpin_for_removal?(cask, force: args.force?, dry_run:)

          Cask::Installer.new(cask, verbose: args.verbose?, force: args.force?).zap(dry_run:)
          casks_to_uninstall << cask
        rescue => e
          if dry_run
            ofail e
          else
            caught_exceptions << e
          end
        end

        if caught_exceptions.count > 1
          raise Cask::MultipleCaskErrors, caught_exceptions
        elsif caught_exceptions.one?
          raise caught_exceptions.fetch(0)
        end
      end
    end
  end
end
