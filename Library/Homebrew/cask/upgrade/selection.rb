# typed: strict
# frozen_string_literal: true

module Cask
  class Upgrade
    sig {
      params(outdated_casks: T::Array[Cask], args: Homebrew::CLI::Args, named: T::Boolean,
             greedy: T.nilable(T::Boolean), greedy_auto_updates: T.nilable(T::Boolean),
             greedy_latest: T.nilable(T::Boolean)).returns(T::Array[[Cask, Cask]])
    }
    def self.upgrade_pairs(outdated_casks, args:, named: false, greedy: false, greedy_auto_updates: false,
                           greedy_latest: false)
      manual_installer_casks = outdated_casks.select do |cask|
        cask.artifacts.any? do |artifact|
          artifact.is_a?(Artifact::Installer) && artifact.manual_install
        end
      end

      if manual_installer_casks.present?
        ofail "Not upgrading these casks because they require manual installation:"
        puts manual_installer_casks.map(&:to_s)
        outdated_casks -= manual_installer_casks
      end

      return [] if outdated_casks.empty?

      if !Homebrew::EnvConfig.no_env_hints? && !named && !greedy && greedy_casks.empty?
        output_hint = false
        if !greedy_auto_updates && outdated_casks.any?(&:auto_updates)
          puts "Also trying to upgrade casks that update themselves (`auto_updates true`)."
          puts "To skip these upgrades, set `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1`."
          output_hint ||= true
        end
        if !greedy_auto_updates && !greedy_latest
          puts "Some self-updating apps and casks without a fixed version may still require"
          puts "`--greedy`, `HOMEBREW_UPGRADE_GREEDY` or `HOMEBREW_UPGRADE_GREEDY_CASKS`."
          output_hint ||= true
        end
        if greedy_auto_updates && !greedy_latest
          puts "To include casks without a fixed version, pass `--greedy-latest`."
          output_hint ||= true
        end
        if !greedy_auto_updates && greedy_latest
          puts "Some self-updating apps may still require `--greedy-auto-updates`."
          output_hint ||= true
        end
        puts "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`)." if output_hint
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
  end
end
