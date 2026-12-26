# typed: strict
# frozen_string_literal: true

module Cask
  class Migrator
    private

    # The new cask is already installed under its own token, so the old cask is a
    # separate installation that needs to be uninstalled rather than moved.
    sig { params(old_caskfile: Pathname, dry_run: T::Boolean).void }
    def uninstall_old_cask(old_caskfile, dry_run:)
      old_token = old_cask.token
      new_token = new_cask.token

      old_caskroom_path = old_cask.caskroom_path
      new_caskroom_path = new_cask.caskroom_path

      # Load the old cask from its own installed caskfile so that its artifacts (rather
      # than the artifacts of the cask it was renamed to) are the ones uninstalled.
      installed_old_cask = CaskLoader.load_from_installed_caskfile(old_caskfile)
      # Artifacts the new cask installs too must be left alone: uninstalling them would
      # remove them from the new cask, which stays installed.
      uninstallable, shared = installed_old_cask.artifacts.partition do |artifact|
        new_cask.artifacts.none? do |new_artifact|
          if artifact.is_a?(Artifact::Relocated)
            # Compare the paths these end up at, which is all that matters on disk.
            new_artifact.is_a?(Artifact::Relocated) && new_artifact.target == artifact.target
          else
            new_artifact.instance_of?(artifact.class) && new_artifact.to_args == artifact.to_args
          end
        end
      end

      if dry_run
        oh1 "Would migrate cask #{Formatter.identifier(old_token)} to #{Formatter.identifier(new_token)}"

        puts "#{new_token} is already installed, so #{old_token} would be uninstalled."
        shared.each { |artifact| puts "#{artifact} would be kept as #{new_token} installs it too." }
        puts "ln -s #{new_caskroom_path.basename} #{old_caskroom_path}"
        return
      end

      oh1 "Migrating cask #{Formatter.identifier(old_token)} to #{Formatter.identifier(new_token)}"
      puts "#{new_token} is already installed, so #{old_token} will be uninstalled."
      shared.each { |artifact| puts "Keeping #{artifact} as #{new_token} installs it too." }

      require "cask/installer"

      installed_old_cask.unpin if installed_old_cask.pinned?
      Installer.new(installed_old_cask, force: true, verbose: Context.current.verbose?,
                    default_uninstall_artifacts: ArtifactSet.new(uninstallable)).uninstall

      FileUtils.rm_rf old_caskroom_path
      FileUtils.ln_s new_caskroom_path.basename, old_caskroom_path
    end

    sig { params(old_caskfile: Pathname, dry_run: T::Boolean).void }
    def move_old_cask(old_caskfile, dry_run:)
      old_token = old_cask.token
      new_token = new_cask.token

      old_caskroom_path = old_cask.caskroom_path
      new_caskroom_path = new_cask.caskroom_path

      old_installed_caskfile = old_caskfile.relative_path_from(old_caskroom_path)
      new_installed_caskfile = old_installed_caskfile.dirname/old_installed_caskfile.basename.sub(
        old_token,
        new_token,
      )

      if dry_run
        oh1 "Would migrate cask #{Formatter.identifier(old_token)} to #{Formatter.identifier(new_token)}"

        puts "rm #{new_caskroom_path}" if new_caskroom_path.symlink?
        puts "cp -r #{old_caskroom_path} #{new_caskroom_path}"
        puts "mv #{new_caskroom_path}/#{old_installed_caskfile} #{new_caskroom_path}/#{new_installed_caskfile}"
        puts "rm -r #{old_caskroom_path}"
        puts "ln -s #{new_caskroom_path.basename} #{old_caskroom_path}"
        if (old_pin_path = old_cask.pin_path).symlink? && (pinned_version = old_cask.pinned_version)
          new_pin_path = new_cask.pin_path
          puts "rm #{old_pin_path}"
          relative_target = (new_caskroom_path/pinned_version).relative_path_from(new_pin_path.dirname)
          puts "ln -s #{relative_target} #{new_pin_path}"
        end
      else
        oh1 "Migrating cask #{Formatter.identifier(old_token)} to #{Formatter.identifier(new_token)}"

        # An earlier rename migration era could leave the new token as an alias symlink
        # pointing at the old directory; remove it so the copy below cannot recurse
        # into its own source.
        FileUtils.rm new_caskroom_path if new_caskroom_path.symlink?

        begin
          FileUtils.cp_r old_caskroom_path, new_caskroom_path
          FileUtils.mv new_caskroom_path/old_installed_caskfile, new_caskroom_path/new_installed_caskfile
          self.class.replace_caskfile_token(new_caskroom_path/new_installed_caskfile, old_token, new_token)
        rescue => e
          FileUtils.rm_rf new_caskroom_path
          raise e
        end

        FileUtils.rm_r old_caskroom_path
        FileUtils.ln_s new_caskroom_path.basename, old_caskroom_path
        if old_cask.pin_path.symlink? && (pinned_version = old_cask.pinned_version)
          begin
            new_cask.pin_path.make_relative_symlink(new_caskroom_path/pinned_version)
            old_cask.unpin
          rescue => e
            opoo "Failed to migrate cask pin from #{old_token} to #{new_token}: #{e}"
          end
        end
      end
    end
  end
end
