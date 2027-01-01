# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(installed_on_request: T::Boolean).void }
    def write_tab(installed_on_request:)
      tab = Tab.create(@cask)
      tab.installed_on_request = installed_on_request
      tab.unpack_dependencies = @unpack_dependencies
      tab.write
    end

    sig { params(timestamp: T.any(Symbol, String)).returns(Pathname) }
    def metadata_subdir(timestamp: :now)
      @metadata_subdir ||= begin
        msd = @cask.metadata_subdir("Casks", timestamp:, create: true)
        raise "unexpected nil metadata_subdir" unless msd

        msd
      end
    end

    sig { params(timestamp: T.any(Symbol, String)).void }
    def save_caskfile(timestamp: :now)
      old_savedir = @cask.metadata_timestamped_path

      return if @cask.source.blank?

      directory = metadata_subdir(timestamp:)
      if @cask.uninstall_flight_blocks?
        # odeprecated "storing Ruby uninstall hooks in the Caskroom", "declarative uninstall steps"
        (directory/"#{@cask.token}.rb").write @cask.source.to_s
      else
        (directory/"#{@cask.token}.json").write JSON.pretty_generate(@cask.to_installed_json_hash)
      end

      FileUtils.rm_r(old_savedir) if old_savedir
    end

    # Record an app's self-update without running any install or uninstall artifacts.
    sig { params(installed: Cask).void }
    def refresh_self_update(installed)
      caskfile = installed.sourcefile_path
      return if caskfile.nil? || cask.source.blank?

      stage = cask.staged_path
      return if Utils.path_occupied?(stage)

      metadata_path = cask.metadata_versioned_path
      return if Utils.path_occupied?(metadata_path) || installed.token != cask.token

      old_stage = installed.staged_path
      return unless old_stage.directory?

      old_metadata_path = installed.metadata_versioned_path
      timestamp_dir = caskfile.dirname.dirname
      return unless same_self_updated_app?(installed, timestamp_dir)

      tab = cask.tab.dup
      return if tab.tap && tab.tap != cask.tap

      tab.installed_on_request = true unless tab.tabfile
      tab.update_caskfile(cask)
      previous_metadata = metadata_path/".previous"
      links = T.let({}, T::Hash[Pathname, Pathname])
      ::Utils::Interrupts.ignore do
        old_stage.rename(stage.to_s)
        begin
          relink_self_update(installed, old_stage, stage, links)
          save_caskfile(timestamp: timestamp_dir.basename.to_s)
          old_metadata_path.rename(previous_metadata.to_s)
          tab.write
        rescue
          Tab.clear_cache
          previous_metadata.rename(old_metadata_path.to_s) if previous_metadata.exist?
          FileUtils.rm_rf(metadata_path)
          stage.rename(old_stage.to_s)
          links.each { |target, link| FileUtils.ln_sf(link, target) }
          raise
        end
        FileUtils.rm_r(previous_metadata)
      end
    rescue => e
      ofail "Could not refresh the installed caskfile for #{cask.full_name}: #{e}"
    end

    sig { void }
    def save_config_file
      @cask.config_path.atomic_write(@cask.config.to_json)
    end

    sig { void }
    def save_download_sha
      return unless @cask.checksumable?

      @cask.download_sha_path.atomic_write(@cask.new_download_sha)
    end

    private

    sig { params(installed: Cask, timestamp_dir: Pathname).returns(T::Boolean) }
    def same_self_updated_app?(installed, timestamp_dir)
      installed.metadata_versioned_path == timestamp_dir.dirname &&
        installed.url&.only_path == cask.url&.only_path &&
        same_install_artifacts?(installed)
    end

    sig { params(installed: Cask).returns(T::Boolean) }
    def same_install_artifacts?(installed)
      install_artifacts = cask.artifacts_list(install_only: true)
      # Ruby flight blocks have no serialisable body to compare.
      return false if install_artifacts.any? { |artifact| artifact.value?(nil) }

      Caskroom.artifacts_equivalent?(installed.artifacts_list(install_only: true), install_artifacts)
    end

    sig { params(installed: Cask, old_stage: Pathname, stage: Pathname, links: T::Hash[Pathname, Pathname]).void }
    def relink_self_update(installed, old_stage, stage, links)
      installed.artifacts.grep(Artifact::Symlinked).each do |artifact|
        target = artifact.target
        next unless target.symlink?

        link = target.readlink
        source = (target.dirname/link).cleanpath
        next if source != artifact.source || source.ascend.exclude?(old_stage)

        links[target] = link
        FileUtils.ln_sf(stage/source.relative_path_from(old_stage), target)
      end
    end
  end
end
