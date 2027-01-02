# typed: strict
# frozen_string_literal: true

module Cask
  class Upgrade
    sig {
      params(
        old_cask:           Cask,
        new_cask:           Cask,
        binaries:           T.nilable(T::Boolean),
        force:              T.nilable(T::Boolean),
        require_sha:        T.nilable(T::Boolean),
        quit:               T::Boolean,
        skip_cask_deps:     T.nilable(T::Boolean),
        verbose:            T.nilable(T::Boolean),
        download_queue:     Homebrew::DownloadQueue,
        new_cask_installer: T.nilable(Installer),
      ).void
    }
    def self.upgrade_cask(
      old_cask, new_cask,
      binaries:, force:, require_sha:, quit:, skip_cask_deps:, verbose:, download_queue:,
      new_cask_installer: nil
    )
      completed = false
      start_time = Time.now
      odebug "Started upgrade process for Cask #{old_cask}"

      old_options = {
        binaries:,
        verbose:,
        force:,
        upgrade:  true,
      }.compact

      old_cask_installer = Installer.new(old_cask, **old_options)
      old_tab = old_cask.tab

      new_cask.config = new_cask.default_config.merge(old_cask.config)

      report_after_staging = new_cask_installer.nil?
      new_cask_installer ||= fallback_installer(new_cask, binaries:, force:, require_sha:, skip_cask_deps:,
                                                verbose:, download_queue:)
      raise CaskError, "Download failed for #{new_cask}." if new_cask_installer.download_failed?

      started_upgrade = false
      new_artifacts_installed = false
      old_signing_identities = T.let({}, T::Hash[String, T.nilable(Quarantine::SigningIdentity)])
      old_user_approved = T.let({}, T::Hash[String, T::Boolean])
      old_unquarantined = T.let({}, T::Hash[String, T::Boolean])
      old_cask.temp = new_cask.temp

      begin
        oh1 "Upgrading #{Formatter.identifier(old_cask)}"
        puts "  #{old_cask.version} -> #{new_cask.version}"

        # Start new cask's installation steps
        new_cask_installer.prelude

        new_cask_installer.record_caveats

        new_cask_installer.fetch

        # This snapshot reads quarantine metadata, so it needs the same guard as the code below that uses it.
        record_signing_identities(old_cask, old_signing_identities, old_user_approved, old_unquarantined)

        # Move the old cask's artifacts back to staging
        old_cask_installer.start_upgrade(successor: new_cask, quit:)
        # And flag it so in case of error
        started_upgrade = true

        # Install the new cask
        new_cask_installer.stage
        ::Utils::Analytics.report_installs(casks: [new_cask_installer]) if report_after_staging

        new_cask_installer.install_artifacts(predecessor: old_cask)
        new_artifacts_installed = true

        if Quarantine.available?
          decision = quarantine_release_decision(old_cask, new_cask, old_signing_identities, old_user_approved,
                                                 old_unquarantined)
          apply_quarantine_decision(new_cask, decision, old_unquarantined, verbose:)
        end

        # If successful, wipe the old cask from staging.
        old_cask_installer.finalize_upgrade

        reopen_apps_after_upgrade(old_cask, new_cask) if quit
      rescue => e
        begin
          new_cask_installer.uninstall_artifacts(successor: old_cask, quit:) if new_artifacts_installed
          # A :latest cask still owns the shared staging path until its backup succeeds.
          if started_upgrade || old_cask.staged_path != new_cask.staged_path
            new_cask_installer.purge_versioned_files
          end
          old_cask_installer.revert_upgrade(predecessor: new_cask) if started_upgrade
        rescue => rollback_error
          opoo "Rolling back the failed upgrade of #{old_cask.token} also failed: " \
               "#{rollback_error.class}: #{rollback_error.message}"
          if (rollback_backtrace = rollback_error.backtrace)
            odebug "Rollback backtrace:", rollback_backtrace
          end
        end
        new_cask_installer.purge_staged_download
        raise e
      end

      # Wait until rollback is no longer possible so failures keep the old
      # receipt, while successful upgrades can load artifacts next time.
      new_cask_installer.write_tab(installed_on_request: old_tab.tabfile.nil? || old_tab.installed_on_request)

      Homebrew.messages.package_installed(new_cask.token, Time.now - start_time)
      completed = true
    ensure
      new_cask.cleanup_temp(retain: !completed)
      old_cask.temp = nil
    end

    sig {
      params(old_cask: Cask, old_signing_identities: T::Hash[String, T.nilable(Quarantine::SigningIdentity)],
             old_user_approved: T::Hash[String, T::Boolean], old_unquarantined: T::Hash[String, T::Boolean])
        .void
    }
    private_class_method def self.record_signing_identities(old_cask, old_signing_identities, old_user_approved,
                                                            old_unquarantined)
      return unless Quarantine.available?

      old_cask.artifacts.grep(Artifact::App).each do |artifact|
        target = artifact.target
        old_user_approved[target.to_s] = target.exist? && Quarantine.user_approved?(target)
        old_unquarantined[target.to_s] = target.exist? && Quarantine.detect(target).blank?
        old_signing_identities[target.to_s] = Quarantine.signing_identity(target)
      end
    end

    sig {
      params(new_cask: Cask, decision: Symbol, old_unquarantined: T::Hash[String, T::Boolean],
             verbose: T.nilable(T::Boolean)).void
    }
    def self.apply_quarantine_decision(new_cask, decision, old_unquarantined, verbose:)
      case decision
      when :release
        if old_unquarantined.value?(true)
          odebug "#{new_cask.token} wasn't quarantined so approving the new version to match."
        end
        new_cask.artifacts.grep(Artifact::App).each do |artifact|
          Quarantine.inherit_user_approval!(download_path: artifact.target)
        rescue CaskQuarantineReleaseError => e
          odebug e
          opoo <<~EOS.chomp
            Could not inherit #{new_cask.token}'s quarantine approval.
            macOS may prompt at next launch.
          EOS
        end
      when :signer_changed
        opoo "#{new_cask.token}'s signer changed so macOS may prompt at next launch."
      when :signer_unverified
        opoo <<~EOS.chomp
          Could not verify #{new_cask.token}'s signer.
          macOS may prompt at next launch.
        EOS
      when :unapproved
        message = "#{new_cask.token} wasn't quarantine approved so not approving now. " \
                  "macOS may prompt at next launch."
        if verbose
          ohai message
        else
          odebug message
        end
      end
    end
    private_class_method :apply_quarantine_decision
  end
end
