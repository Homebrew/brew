# typed: strict
# frozen_string_literal: true

require "utils/shell"

require "abstract_command"
require "caveats"
require "unlink"

module Homebrew
  module Cmd
    class Link < AbstractCommand
      cmd_args do
        description <<~EOS
          Symlink all of <formula>'s installed files or <cask>'s binaries, manpages
          and shell completions into Homebrew's prefix. This is done automatically
          when you install formulae and casks but can be useful for manual
          installations.
        EOS
        switch "--overwrite",
               description: "Delete files that already exist in the prefix while linking."
        switch "-n", "--dry-run",
               description: "List files which would be linked or deleted by " \
                            "`brew link --overwrite` without actually linking or deleting any files."
        switch "-f", "--force",
               description: "Link keg-only formulae, except those that could override macOS software " \
                            "in the default prefix. For casks, overwrite existing symlinks from the same cask."
        switch "--HEAD",
               description: "Link the HEAD version of the formula if it is installed."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."

        conflicts "--formula", "--cask"
        conflicts "--HEAD", "--cask"

        named_args [:installed_formula, :installed_cask], min: 1
      end

      sig { override.void }
      def run
        kegs, casks = if args.HEAD?
          args.named.to_kegs_to_casks(only: :formula, method: :kegs)
        else
          args.named.to_kegs_to_casks(method: :latest_kegs)
        end
        if args.HEAD?
          kegs = kegs.group_by(&:name).filter_map do |name, resolved_kegs|
            head_keg = resolved_kegs.find { |keg| keg.version.head? }
            next head_keg if head_keg.present?

            opoo <<~EOS
              No HEAD keg installed for #{name}
              To install, run:
                brew install --HEAD #{name}
            EOS

            nil
          end
        end

        kegs.freeze.each { |keg| link_keg(keg) }

        casks.each do |cask|
          raise Cask::CaskNotInstalledError, cask unless cask.installed?
          raise Cask::CaskUnreadableError.new(cask, "try reinstalling it.") unless cask.sourcefile_path

          artifacts = cask.artifacts.grep(Cask::Artifact::Symlinked)
          conflict = artifacts.find do |artifact|
            artifact.link_action(force: args.force?, overwrite: args.overwrite?) == :conflict
          end
          if conflict
            raise Cask::CaskError, <<~EOS
              Could not link #{cask}: #{conflict.target} already exists.
              To force the link and overwrite all conflicting files:
                brew link --cask --overwrite #{cask}
            EOS
          end

          link_cask_artifacts(artifacts)
        end
      end

      private

      sig { params(artifacts: T::Array[Cask::Artifact::Symlinked]).void }
      def link_cask_artifacts(artifacts)
        puts(args.overwrite? ? "Would remove:" : "Would link:") if args.dry_run?
        artifacts.each do |artifact|
          artifact.install_phase(force: args.force?, overwrite: args.overwrite?, dry_run: args.dry_run?,
                                 verbose: args.verbose?)
        end
      end

      sig { params(keg: Keg).void }
      def link_keg(keg)
        keg_only = Formulary.keg_only?(keg.rack)
        formula = begin
          keg.to_formula
        rescue FormulaUnavailableError
          # Not all kegs may belong to current formulae
          nil
        end
        requires_force = keg_only && !formula&.keg_only_reason&.versioned_formula?

        if keg.linked?
          opoo "Already linked: #{keg}"
          name_and_flag = +""
          name_and_flag << "--HEAD " if args.HEAD?
          name_and_flag << "--force " if requires_force
          name_and_flag << keg.name
          puts <<~EOS
            To relink, run:
              brew unlink #{keg.name} && brew link #{name_and_flag}
          EOS
          return
        end

        if args.dry_run?
          puts(args.overwrite? ? "Would remove:" : "Would link:")
          keg.link(overwrite: args.overwrite?, dry_run: args.dry_run?, verbose: args.verbose?)
          puts_keg_only_path_message(keg) if requires_force
          return
        end

        return if keg_only && refuse_keg_only_link?(keg, formula, requires_force:)

        Unlink.unlink_link_overwrite_formulae(formula, verbose: args.verbose?) if formula

        create_links(keg, requires_force:)
      end

      sig { params(keg: Keg, requires_force: T::Boolean).void }
      def create_links(keg, requires_force:)
        keg.lock do
          print "Linking #{keg}... "
          puts if args.verbose?

          begin
            n = keg.link(overwrite: args.overwrite?, dry_run: args.dry_run?, verbose: args.verbose?)
          rescue Keg::LinkError
            puts
            raise
          else
            puts "#{n} symlinks created."
          end

          if requires_force && !Homebrew::EnvConfig.developer?
            puts_keg_only_path_message(keg)
          end
        end
      end

      sig { params(keg: Keg, formula: T.nilable(Formula), requires_force: T::Boolean).returns(T::Boolean) }
      def refuse_keg_only_link?(keg, formula, requires_force:)
        if HOMEBREW_PREFIX.to_s == HOMEBREW_DEFAULT_PREFIX && formula.present? &&
           formula.keg_only_reason&.by_macos?
          hints = Caveats.new(formula).keg_only_text(skip_reason: true)&.strip
          message = "Did not link #{keg.name} because it would override software provided by macOS."
          message += "\n#{hints}" if hints.present?
          opoo message
          return true
        end

        if requires_force && !args.force?
          opoo "#{keg.name} is keg-only and must be linked with `--force`."
          puts_keg_only_path_message(keg)
          return true
        end

        false
      end

      sig { params(keg: Keg).void }
      def puts_keg_only_path_message(keg)
        bin = keg/"bin"
        sbin = keg/"sbin"
        return if !bin.directory? && !sbin.directory?

        opt = HOMEBREW_PREFIX/"opt/#{keg.name}"
        puts "\nTo put #{keg.name} first in your PATH, run:"
        if bin.directory?
          bin_profile = Utils::Shell.prepend_path_in_profile((opt/"bin").to_s)
          puts "  #{bin_profile}"
        end
        return unless sbin.directory?

        sbin_profile = Utils::Shell.prepend_path_in_profile((opt/"sbin").to_s)
        puts "  #{sbin_profile}"
      end
    end
  end
end
