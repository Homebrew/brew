# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(successor: T.nilable(Cask), dry_run: T::Boolean).void }
    def uninstall(successor: nil, dry_run: false)
      if dry_run
        puts "Would uninstall Cask #{@cask}"
        return
      end

      completed = false
      load_installed_caskfile!
      oh1 "Uninstalling Cask #{Formatter.identifier(@cask)}"
      uninstall_artifacts(clear: true, successor:)
      if !reinstall? && !upgrade?
        remove_tabfile
        remove_download_sha
        remove_config_file
      end
      purge_versioned_files
      purge_caskroom_path if force?
      completed = true
    ensure
      @cask.cleanup_temp(retain: !completed) if !dry_run && !reinstall? && !upgrade?
    end

    sig { void }
    def remove_tabfile
      tabfile = @cask.tab.tabfile
      FileUtils.rm_f tabfile if tabfile
      rmdir_if_possible(@cask.config_path.parent)
    end

    sig { void }
    def remove_config_file
      FileUtils.rm_f @cask.config_path
      rmdir_if_possible(@cask.config_path.parent)
    end

    sig { void }
    def remove_download_sha
      FileUtils.rm_f @cask.download_sha_path
      rmdir_if_possible(@cask.download_sha_path.parent)
    end

    sig { params(dry_run: T::Boolean).void }
    def zap(dry_run: false)
      if dry_run
        puts "Would uninstall Cask #{@cask}"
        return
      end

      completed = false
      load_installed_caskfile!
      oh1 "Zapping Cask #{Formatter.identifier(@cask)}"
      zap_stanzas = @cask.artifacts.grep(Artifact::Zap)
      opoo "No zap stanza present for Cask '#{@cask}'" if zap_stanzas.empty?
      uninstall_artifacts(clear: true, zap_stanzas:)
      ohai "Removing all staged versions of Cask '#{@cask}'"
      purge_caskroom_path
      completed = true
    ensure
      @cask.cleanup_temp(retain: !completed) if !dry_run && !reinstall? && !upgrade?
    end

    sig { params(path: Pathname).void }
    def gain_permissions_remove(path)
      Utils.gain_permissions_remove(path, command: @command)
    end

    sig { void }
    def purge_versioned_files
      ohai "Purging files for version #{@cask.version} of Cask #{@cask}"

      # versioned staged distribution
      gain_permissions_remove(@cask.staged_path) if @cask.staged_path.exist?

      # Cask metadata
      if @cask.metadata_versioned_path.directory?
        @cask.metadata_versioned_path.children.each do |subdir|
          gain_permissions_remove(subdir)
        end

        rmdir_if_possible(@cask.metadata_versioned_path)
      end
      rmdir_if_possible(@cask.metadata_main_container_path) unless upgrade?

      # toplevel staged distribution
      rmdir_if_possible(@cask.caskroom_path) unless upgrade?

      remove_broken_caskroom_symlinks
    end

    sig { void }
    def purge_caskroom_path
      odebug "Purging all staged versions of Cask #{@cask}"
      gain_permissions_remove(@cask.caskroom_path)
      remove_broken_caskroom_symlinks
    end

    private

    # Remove Caskroom symlinks (e.g. from cask renames) that removing this cask's
    # directory has broken, whatever the symlink is named.
    sig { void }
    def remove_broken_caskroom_symlinks
      return unless Caskroom.path.directory?

      Caskroom.path.children.each do |link|
        next if !link.symlink? || link.exist?
        next if link.readlink.basename != @cask.caskroom_path.basename

        FileUtils.rm link
      end
    end
  end
end
