# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { void }
    def install
      completed = false
      raise CaskError, "Download failed for #{@cask}." if download_failed?

      start_time = Time.now
      odebug "Cask::Installer#install"

      Migrator.migrate_if_needed(@cask)

      old_config = @cask.config
      predecessor = @cask if reinstall? && @cask.installed?

      prelude

      record_caveats
      fetch
      uninstall_existing_cask if reinstall?

      backup if force? && @cask.staged_path.exist? && @cask.metadata_versioned_path.exist?

      oh1 "Installing Cask #{Formatter.identifier(@cask)}"
      stage

      @cask.config = @cask.default_config.merge(old_config)

      install_artifacts(predecessor:)

      tab = Tab.create(@cask)
      tab.installed_on_request = installed_on_request?
      tab.write

      purge_backed_up_versioned_files

      puts summary
      end_time = Time.now
      Homebrew.messages.package_installed(@cask.token, end_time - start_time)
      completed = true
    rescue => e
      begin
        restore_backup
      ensure
        purge_staged_download
      end
      raise e
    ensure
      @cask.cleanup_temp(retain: !completed)
    end

    sig { void }
    def check_deprecate_disable
      deprecate_disable_type = DeprecateDisable.type(@cask)
      return if deprecate_disable_type.nil?

      message = DeprecateDisable.message(@cask).to_s
      message_full = "#{@cask.token} has been #{message}"

      case deprecate_disable_type
      when :deprecated
        opoo message_full
      when :disabled
        GitHub::Actions.puts_annotation_if_env_set!(:error, message)
        raise CaskCannotBeInstalledError.new(@cask, message)
      end
    end

    # Installed casks to remove before exercising this cask in CI.
    sig { returns(T::Array[String]) }
    def installed_conflicts
      @cask.conflicts_with.to_h.fetch(:cask, []).select { |token| installed_cask_conflict(token) }
    end

    sig { void }
    def check_conflicts
      @cask.conflicts_with.to_h.fetch(:cask, []).each do |token|
        conflict = installed_cask_conflict(token)
        raise CaskConflictError.new(@cask, conflict) if conflict
      end
    end

    sig { void }
    def uninstall_existing_cask
      return unless @cask.installed?

      # Always force uninstallation, ignore method parameter
      cask_installer = Installer.new(@cask, verbose: verbose?, force: true, upgrade: upgrade?, reinstall: true)
      zap? ? cask_installer.zap : cask_installer.uninstall(successor: @cask)
    end

    sig { returns(String) }
    def summary
      s = +""
      s << "#{Homebrew::EnvConfig.install_badge}  " unless Homebrew::EnvConfig.no_emoji?
      action = upgrade? ? "upgraded" : "installed"
      s << "#{@cask} was successfully #{action}."
      s.freeze
    end

    private

    sig { params(token: String).returns(T.nilable(Cask)) }
    def installed_cask_conflict(token)
      tap, = Tap.with_cask_token(token)
      return if tap && !tap.installed?

      if (installed_caskfile = Caskroom.cask_installed_caskfile(token))
        return Cask.new(CaskLoader.token_from_path(installed_caskfile))
      end

      conflict = CaskLoader.load(token)
      conflict if conflict.installed?
    rescue CaskUnavailableError, Homebrew::UntrustedTapError
      nil # Ignore conflicting Casks that are unavailable or untrusted.
    end
  end
end
