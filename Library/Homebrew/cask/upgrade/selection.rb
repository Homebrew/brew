# typed: strict
# frozen_string_literal: true

module Cask
  class Upgrade
    sig {
      params(outdated_casks: T::Array[Cask], args: Homebrew::CLI::Args, named: T::Boolean,
             greedy: T.nilable(T::Boolean), greedy_auto_updates: T.nilable(T::Boolean),
             greedy_latest: T.nilable(T::Boolean), latest_cask_installed: T::Boolean).returns(T::Array[[Cask, Cask]])
    }
    def self.upgrade_pairs(outdated_casks, args:, named: false, greedy: false, greedy_auto_updates: false,
                           greedy_latest: false, latest_cask_installed: true)
      manual_installer_casks = outdated_casks.select(&:manual_installer?)

      if manual_installer_casks.present?
        ofail "Not upgrading these casks because they require manual installation:"
        puts manual_installer_casks.map(&:to_s)
        outdated_casks -= manual_installer_casks
      end

      return [] if outdated_casks.empty?

      if !Homebrew::EnvConfig.no_env_hints? && !named && !greedy && greedy_casks.empty?
        print_greedy_hints(outdated_casks, greedy_auto_updates:, greedy_latest:, latest_cask_installed:)
      end

      outdated_casks.filter_map do |c|
        loaded_cask = if c.installed? && (installed_caskfile = c.installed_caskfile)
          begin
            CaskLoader.load_from_installed_caskfile(installed_caskfile)
          rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError
            CaskLoader.recover_from_installed_caskfile(installed_caskfile, fallback_cask: c)
          end
        end

        if loaded_cask.nil?
          message = <<~EOS
            Could not load the installed metadata for #{c.token}.
            To reinstall it, run:
              brew reinstall --cask --force #{c.token}
          EOS
          args.named.present? ? ofail(message) : opoo(message)
          next
        end

        [loaded_cask, c]
      end
    end

    sig {
      params(outdated_casks: T::Array[Cask], greedy_auto_updates: T.nilable(T::Boolean),
             greedy_latest: T.nilable(T::Boolean), latest_cask_installed: T::Boolean).void
    }
    def self.print_greedy_hints(outdated_casks, greedy_auto_updates:, greedy_latest:, latest_cask_installed:)
      if !greedy_auto_updates && outdated_casks.any?(&:auto_updates)
        puts "Also trying to upgrade casks that update themselves (`auto_updates true`)."
        puts "To skip these upgrades, set `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1`."
      end
      suggest_greedy_auto_updates = !greedy_auto_updates && Homebrew::EnvConfig.upgrade_auto_updates_casks?
      suggest_greedy_latest = !greedy_latest && latest_cask_installed
      if suggest_greedy_auto_updates && suggest_greedy_latest
        puts "Some self-updating apps and casks without a fixed version may require"
        puts "`--greedy`, `HOMEBREW_UPGRADE_GREEDY` or `HOMEBREW_UPGRADE_GREEDY_CASKS`."
      elsif suggest_greedy_latest
        puts "To include casks without a fixed version, pass `--greedy-latest`."
      elsif suggest_greedy_auto_updates
        puts "Some self-updating apps may require `--greedy-auto-updates`."
      end
      return if !suggest_greedy_latest && !suggest_greedy_auto_updates

      puts "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`)."
    end
    private_class_method :print_greedy_hints
  end
end
