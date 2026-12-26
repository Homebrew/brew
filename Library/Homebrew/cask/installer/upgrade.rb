# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(successor: T.nilable(Cask), quit: T::Boolean).void }
    def start_upgrade(successor:, quit: true)
      if OnSystem.os_condition_met?(:ventura, :or_newer)
        artifacts.grep(Artifact::App).each do |app|
          next if !app.target.directory? || app.target.symlink? || app.target.owned?

          Quarantine.check_app_management_permissions!(app: app.target, command: @command, action: "upgrade")
        end
      end
      uninstall_artifacts(successor:, quit:)
      backup
    end

    sig { void }
    def backup
      bp = backup_path
      raise "unexpected nil backup_path" unless bp

      bmp = backup_metadata_path
      raise "unexpected nil backup_metadata_path" unless bmp

      # The staged files may already be gone (e.g. an out-of-band cask update);
      # skip the rename rather than raising and aborting the upgrade.
      @cask.staged_path.rename bp.to_s if @cask.staged_path.exist?
      @cask.metadata_versioned_path.rename bmp.to_s if @cask.metadata_versioned_path.exist?
    end

    sig { void }
    def restore_backup
      bp = backup_path
      return unless bp

      bmp = backup_metadata_path
      return unless bmp

      return if !bp.directory? || !bmp.directory?

      FileUtils.rm_r(@cask.staged_path) if @cask.staged_path.exist?
      FileUtils.rm_r(@cask.metadata_versioned_path) if @cask.metadata_versioned_path.exist?

      bp.rename @cask.staged_path.to_s
      bmp.rename @cask.metadata_versioned_path.to_s
    end

    sig { params(predecessor: Cask).void }
    def revert_upgrade(predecessor:)
      opoo "Reverting upgrade for Cask #{@cask}"
      restore_backup
      install_artifacts(predecessor:, keep_on_failure: true)
    end

    sig { void }
    def finalize_upgrade
      ohai "Purging files for version #{@cask.version} of Cask #{@cask}"

      purge_backed_up_versioned_files

      puts summary
    end

    sig { returns(T.nilable(Pathname)) }
    def backup_path
      return if @cask.staged_path.nil?

      Pathname("#{@cask.staged_path}.upgrading")
    end

    sig { returns(T.nilable(Pathname)) }
    def backup_metadata_path
      return if @cask.metadata_versioned_path.nil?

      Pathname("#{@cask.metadata_versioned_path}.upgrading")
    end

    sig { void }
    def purge_backed_up_versioned_files
      # versioned staged distribution
      backup = backup_path
      gain_permissions_remove(backup) if backup&.exist?

      # Cask metadata
      bmp = backup_metadata_path
      return unless bmp&.directory?

      bmp.children.each do |subdir|
        gain_permissions_remove(subdir)
      end
      rmdir_if_possible(bmp)
    end
  end
end
