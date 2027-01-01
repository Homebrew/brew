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
        latest_casks:        T.nilable(T::Array[Cask]),
        refresh_metadata:    T::Boolean,
      ).returns(T::Array[Cask])
    }
    def self.outdated_casks(casks, args:, force:, quiet:,
                            greedy: false, greedy_latest: false, greedy_auto_updates: false,
                            summary_pinned: nil, summary_disabled: nil, latest_casks: nil, refresh_metadata: false)
      greedy = true if Homebrew::EnvConfig.upgrade_greedy?
      on_self_update = ->(cask, installed) { Installer.new(cask).refresh_self_update(installed) } if refresh_metadata

      named = casks.any?
      candidates = named ? casks : installed_casks(args, latest_casks:)
      outdated_casks = candidates.select do |cask|
        raise CaskNotInstalledError, cask if named && !cask.installed? && !force

        if cask.disabled?
          summary_disabled&.push(cask.full_name)
          opoo "Not upgrading #{cask.token}, it is #{DeprecateDisable.message(cask)}" unless quiet
          next false
        end

        unless named
          cask_greedy = greedy || greedy_casks.include?(cask.token)
          next cask.outdated_version(greedy: cask_greedy, greedy_latest:, greedy_auto_updates:, &on_self_update)
        end

        named_cask_outdated?(cask, quiet:, &on_self_update)
      end

      exclude_pinned_casks(outdated_casks, summary_pinned:, quiet:, named:)
    end

    sig { params(args: Homebrew::CLI::Args, latest_casks: T.nilable(T::Array[Cask])).returns(T::Array[Cask]) }
    def self.installed_casks(args, latest_casks:)
      casks = Caskroom.casks(config: Config.from_args(args))
      latest_casks&.concat(casks.select { |cask| cask.version&.latest? })
      casks
    end
    private_class_method :installed_casks

    sig {
      params(cask: Cask, quiet: T.nilable(T::Boolean),
             on_self_update: T.nilable(T.proc.params(cask: Cask, installed: Cask).void))
        .returns(T::Boolean)
    }
    private_class_method def self.named_cask_outdated?(cask, quiet:, &on_self_update)
      version = cask.version
      reason = if version.nil?
        "no version is available for the current platform"
      elsif cask.outdated_version(greedy: true, &on_self_update)
        return true
      elsif cask.auto_updates_app?
        "no newer app version was detected"
      elsif version.latest?
        "the downloaded artifact has not changed"
      else
        "the latest version is already installed"
      end
      opoo "Not upgrading #{cask.token}, #{reason}" unless quiet
      false
    end

    sig {
      params(outdated_casks: T::Array[Cask], summary_pinned: T.nilable(T::Array[VersionChange]),
             quiet: T.nilable(T::Boolean), named: T::Boolean).returns(T::Array[Cask])
    }
    def self.exclude_pinned_casks(outdated_casks, summary_pinned:, quiet:, named:)
      pinned_casks, outdated_casks = outdated_casks.partition(&:pinned?)
      pinned_versions = pinned_casks.map do |cask|
        VersionChange.new(name: cask.full_name, new_version: cask.installed_version.to_s)
      end
      summary_pinned&.concat(pinned_versions)

      show_pinned = !quiet && summary_pinned.nil?
      if pinned_casks.any? && (show_pinned || named)
        message = "Not upgrading #{pinned_casks.count} pinned #{::Utils.pluralize("package", pinned_casks.count)}:"
        named ? ofail(message) : opoo(message)
        $stderr.puts Formatter.version_changes(pinned_versions).join("\n") if show_pinned
      end

      outdated_casks
    end
    private_class_method :exclude_pinned_casks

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
