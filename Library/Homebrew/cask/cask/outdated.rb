# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    sig { returns(T::Boolean) }
    def checksumable?
      return false if (url = self.url).nil? || url.to_s.blank?

      DownloadStrategyDetector.detect(url.to_s, url.using) <= AbstractFileDownloadStrategy || false
    end

    sig { returns(Pathname) }
    def download_sha_path
      metadata_main_container_path/"LATEST_DOWNLOAD_SHA256"
    end

    sig { returns(String) }
    def new_download_sha
      require "cask/installer"

      # Call checksumable? before hashing
      @new_download_sha ||= Installer.new(self, verify_download_integrity: false)
                                     .download(quiet: true)
                                     .instance_eval { |x| Digest::SHA256.file(x).hexdigest }
    end

    sig { returns(T::Boolean) }
    def outdated_download_sha?
      return true unless checksumable?

      current_download_sha = download_sha_path.read if download_sha_path.exist?
      current_download_sha.blank? || current_download_sha != new_download_sha
    end

    # Check if the installed cask is outdated.
    #
    # @api internal
    sig {
      params(
        greedy:              T::Boolean,
        greedy_latest:       T.nilable(T::Boolean),
        greedy_auto_updates: T.nilable(T::Boolean),
        minimum_version:     T.nilable(String),
      ).returns(T::Boolean)
    }
    def outdated?(greedy: false, greedy_latest: false, greedy_auto_updates: false, minimum_version: nil)
      # Disabled casks cannot be upgraded, even when a newer version is available.
      return false if disabled?

      if minimum_version.present?
        require "minimum_version"

        return Homebrew::MinimumVersion.cask_installed_below?(self, minimum_version)
      end

      !outdated_version(greedy:, greedy_latest:,
                        greedy_auto_updates:).nil?
    end

    # Whether the cask has a version that can be checked against a single self-updating app.
    sig { returns(T::Boolean) }
    def auto_updates_app?
      version = self.version
      !!(auto_updates == true && version.present? && !version.latest? && artifacts.one?(Artifact::App))
    end

    # Upgrade callers can record a current or newer app without reinstalling it.
    sig {
      params(greedy: T::Boolean, greedy_latest: T.nilable(T::Boolean), greedy_auto_updates: T.nilable(T::Boolean),
             on_self_update: T.nilable(T.proc.params(cask: Cask, installed: Cask).void)).returns(T.nilable(String))
    }
    def outdated_version(greedy: false, greedy_latest: false, greedy_auto_updates: false, &on_self_update)
      # special case: tap version is not available
      return unless (version = self.version)

      if version.latest?
        return installed_version if (greedy || greedy_latest) && outdated_download_sha?

        return
      end

      installed = installed_version
      return if installed.nil? || installed == version

      outdated_app_version(installed, greedy:, greedy_auto_updates:, &on_self_update)
    end

    sig {
      params(
        greedy:              T::Boolean,
        verbose:             T::Boolean,
        json:                T::Boolean,
        greedy_latest:       T::Boolean,
        greedy_auto_updates: T::Boolean,
      ).returns(T.any(String, T::Hash[Symbol, T.untyped]))
    }
    def outdated_info(greedy, verbose, json, greedy_latest, greedy_auto_updates)
      return token if !verbose && !json

      installed_version = outdated_version(greedy:, greedy_latest:,
                                           greedy_auto_updates:).to_s

      if json
        {
          name:               token,
          installed_versions: [installed_version],
          current_version:    version,
          pinned:             pinned?,
          pinned_version:,
        }
      else
        pinned = " [pinned at #{pinned_version}]" if pinned?

        "#{token} (#{installed_version}) != #{version}#{pinned}"
      end
    end

    private

    sig {
      params(installed: String, greedy: T::Boolean, greedy_auto_updates: T.nilable(T::Boolean),
             on_self_update: T.nilable(T.proc.params(cask: Cask, installed: Cask).void))
        .returns(T.nilable(String))
    }
    def outdated_app_version(installed, greedy:, greedy_auto_updates:, &on_self_update)
      if auto_updates_app?
        upgrade = greedy || greedy_auto_updates || Homebrew::EnvConfig.upgrade_auto_updates_casks?
        # A self-update is still recorded for a cask that must not be upgraded.
        return if !upgrade && on_self_update.nil?

        installed if auto_updates_bundle_outdated?(installed, &on_self_update) && upgrade
      elsif !auto_updates || greedy || greedy_auto_updates
        installed
      end
    end

    sig { params(first: T.nilable(String), second: T.nilable(String)).returns(T.nilable(Integer)) }
    def compare_version_strings(first, second)
      return if first.blank? || second.blank?
      return if first.split(".").size != second.split(".").size

      Version.new(first) <=> Version.new(second)
    rescue
      # Only reached with a version that is not a String, which the signature rejects whenever runtime type
      # checks are on, as they are in tests.
      # simplecov:disable
      nil
      # simplecov:enable
    end

    sig { params(installed_version: String).returns(T::Boolean) }
    def recorded_version_outdated?(installed_version)
      return false unless (version = self.version)

      recorded_short, recorded_build = installed_version.split(",")
      tap_short, *tap_builds = version.csv
      if recorded_short.blank? || recorded_build.blank? || tap_short.blank? || tap_builds.empty?
        return Version.new(installed_version) < version
      end

      short_version = Version.new(recorded_short)
      return short_version < tap_short if short_version != tap_short

      build = Version.new(recorded_build)
      tap_builds.all? { |tap_build| build < tap_build }
    end
  end
end
