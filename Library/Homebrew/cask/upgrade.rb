# typed: strict
# frozen_string_literal: true

require "env_config"
require "cask/config"
require "cask/quarantine"
require "deprecate_disable"
require "install"
require "upgrade"
require "version_change"
require "utils/output"
require "cask/installer"

module Cask
  class Upgrade
    extend ::Utils::Output::Mixin

    sig { returns(T::Array[String]) }
    def self.greedy_casks
      if (upgrade_greedy_casks = Homebrew::EnvConfig.upgrade_greedy_casks.presence)
        upgrade_greedy_casks.split
      else
        []
      end
    end

    sig {
      params(
        casks:               T::Array[Cask],
        args:                Homebrew::CLI::Args,
        force:               T.nilable(T::Boolean),
        quiet:               T.nilable(T::Boolean),
        greedy:              T.nilable(T::Boolean),
        greedy_latest:       T.nilable(T::Boolean),
        greedy_auto_updates: T.nilable(T::Boolean),
        summary_pinned:      T.nilable(T::Array[VersionChange]),
        summary_disabled:    T.nilable(T::Array[String]),
        refresh_metadata:    T::Boolean,
      ).returns(T::Array[Cask])
    }
    def self.outdated_casks(casks, args:, force:, quiet:,
                            greedy: false, greedy_latest: false, greedy_auto_updates: false,
                            summary_pinned: nil, summary_disabled: nil, refresh_metadata: false)
      greedy = true if Homebrew::EnvConfig.upgrade_greedy?
      on_self_update = ->(cask, installed) { Installer.new(cask).refresh_self_update(installed) } if refresh_metadata

      outdated_casks = if casks.empty?
        Caskroom.casks(config: Config.from_args(args)).select do |cask|
          if cask.disabled?
            summary_disabled&.push(cask.full_name)
            opoo "Not upgrading #{cask.token}, it is #{DeprecateDisable.message(cask)}" unless quiet
            next false
          end

          cask_greedy = greedy || greedy_casks.include?(cask.token)
          cask.outdated_version(greedy: cask_greedy, greedy_latest:, greedy_auto_updates:, &on_self_update)
        end
      else
        casks.select do |cask|
          raise CaskNotInstalledError, cask if !cask.installed? && !force

          if cask.disabled?
            summary_disabled&.push(cask.full_name)
            opoo "Not upgrading #{cask.token}, it is #{DeprecateDisable.message(cask)}" unless quiet
            next false
          end

          version = cask.version
          if version.nil?
            opoo "Not upgrading #{cask.token}, no version is available for the current platform" unless quiet
            false
          elsif cask.outdated_version(greedy: true, &on_self_update)
            true
          elsif cask.auto_updates_app?
            opoo "Not upgrading #{cask.token}, no newer app version was detected" unless quiet
            false
          elsif version.latest?
            opoo "Not upgrading #{cask.token}, the downloaded artifact has not changed" unless quiet
            false
          else
            opoo "Not upgrading #{cask.token}, the latest version is already installed" unless quiet
            false
          end
        end
      end

      pinned_casks = outdated_casks.select(&:pinned?)
      outdated_casks -= pinned_casks
      pinned_versions = pinned_casks.map do |cask|
        VersionChange.new(name: cask.full_name, old_version: cask.installed_version.to_s,
                          new_version: cask.version.to_s)
      end
      summary_pinned&.concat(pinned_versions)

      if pinned_casks.any? && ((!quiet && summary_pinned.nil?) || casks.any?)
        message = "Not upgrading #{pinned_casks.count} pinned #{::Utils.pluralize("package", pinned_casks.count)}:"
        casks.any? ? ofail(message) : opoo(message)
        $stderr.puts Formatter.version_changes(pinned_versions).join("\n") if
          !quiet && summary_pinned.nil?
      end

      outdated_casks
    end

    sig { params(cask_upgrades: T::Array[VersionChange], dry_run: T.nilable(T::Boolean), verb: String).void }
    def self.show_upgrade_summary(cask_upgrades, dry_run: false, verb: "Upgrading")
      cask_upgrades = cask_upgrades.uniq
      return if cask_upgrades.empty?

      verb = "Would upgrade" if dry_run
      oh1 "#{verb} #{cask_upgrades.count} outdated #{::Utils.pluralize("package", cask_upgrades.count)}:"
      puts Formatter.version_changes(cask_upgrades).join("\n")
    end
  end

  require_relative "upgrade/selection"
  require_relative "upgrade/batch"
  require_relative "upgrade/installation"
  require_relative "upgrade/recovery"
end
