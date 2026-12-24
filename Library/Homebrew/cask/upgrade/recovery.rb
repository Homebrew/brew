# typed: strict
# frozen_string_literal: true

module Cask
  class Upgrade
    sig {
      params(
        old_cask:               Cask,
        new_cask:               Cask,
        old_signing_identities: T::Hash[String, T.nilable(Quarantine::SigningIdentity)],
        old_user_approved:      T::Hash[String, T::Boolean],
        old_unquarantined:      T::Hash[String, T::Boolean],
      ).returns(Symbol)
    }
    def self.quarantine_release_decision(old_cask, new_cask, old_signing_identities, old_user_approved,
                                         old_unquarantined)
      old_app_artifacts = old_cask.artifacts.grep(Artifact::App)
      new_app_artifacts = new_cask.artifacts.grep(Artifact::App)
      return :skip if old_app_artifacts.empty? || old_app_artifacts.length != new_app_artifacts.length
      return :unapproved unless old_app_artifacts.all? do |artifact|
        # An app with no quarantine attribute already launches without a Gatekeeper prompt, so carry
        # that state forward as well: an app whose own updater replaced the bundle should not cost the
        # user a prompt at its next upgrade. The signing identity is still checked below.
        old_user_approved.fetch(artifact.target.to_s, false) ||
        old_unquarantined.fetch(artifact.target.to_s, false)
      end

      old_app_artifacts.each_with_index do |artifact, index|
        old_identity = old_signing_identities[artifact.target.to_s]
        return :signer_unverified if old_identity.nil?

        identity_matches = Quarantine.signing_identity_match(new_app_artifacts.fetch(index).target, old_identity)
        return :signer_unverified if identity_matches.nil?
        return :signer_changed unless identity_matches
      end

      :release
    rescue
      :skip
    end

    sig { params(old_cask: Cask, new_cask: Cask).void }
    def self.reopen_apps_after_upgrade(old_cask, new_cask)
      bundle_ids = old_cask.artifacts
                           .grep(Artifact::Uninstall)
                           .flat_map(&:bundle_ids_to_reopen)
      return if bundle_ids.empty?

      # Re-register newly installed apps with Launch Services before reopening
      lsregister = Pathname(
        "/System/Library/Frameworks/CoreServices.framework" \
        "/Frameworks/LaunchServices.framework/Support/lsregister",
      )
      if lsregister.executable?
        new_cask.artifacts.grep(Artifact::App).each do |artifact|
          system(lsregister.to_s, "-f", artifact.target.to_s) if artifact.target.exist?
        end
      end

      applications = ::Utils.pluralize("application", bundle_ids.count, include_count: true)
      ohai "Reopening #{applications} closed during upgrade:"
      bundle_ids.each do |bundle_id|
        puts bundle_id
        # Let Launch Services supply the user's environment.
        system("open", "-b", bundle_id, unsetenv_others: true)
      end
    end
    private_class_method :reopen_apps_after_upgrade

    sig {
      params(new_cask: Cask, binaries: T.nilable(T::Boolean), force: T.nilable(T::Boolean),
             require_sha: T.nilable(T::Boolean), skip_cask_deps: T.nilable(T::Boolean),
             verbose: T.nilable(T::Boolean), download_queue: Homebrew::DownloadQueue).returns(Installer)
    }
    def self.fallback_installer(new_cask, binaries:, force:, require_sha:, skip_cask_deps:, verbose:, download_queue:)
      Installer.new(new_cask, **{ binaries:, force:, require_sha:, skip_cask_deps:, verbose: }.compact,
                    upgrade: true, defer_fetch: true, download_queue:)
    end
    private_class_method :fallback_installer
  end
end
