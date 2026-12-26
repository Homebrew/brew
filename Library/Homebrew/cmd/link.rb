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

          puts(args.overwrite? ? "Would remove:" : "Would link:") if args.dry_run?
          artifacts.each do |artifact|
            artifact.install_phase(force: args.force?, overwrite: args.overwrite?, dry_run: args.dry_run?,
                                   verbose: args.verbose?)
          end
        end
      end
    end

    require_relative "link/linking"
  end
end
