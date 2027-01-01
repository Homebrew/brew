# typed: strict
# frozen_string_literal: true

module Cask
  class Upgrade
    sig {
      params(
        casks:                      Cask,
        args:                       Homebrew::CLI::Args,
        force:                      T.nilable(T::Boolean),
        greedy:                     T.nilable(T::Boolean),
        greedy_latest:              T.nilable(T::Boolean),
        greedy_auto_updates:        T.nilable(T::Boolean),
        dry_run:                    T.nilable(T::Boolean),
        skip_cask_deps:             T.nilable(T::Boolean),
        verbose:                    T.nilable(T::Boolean),
        quiet:                      T.nilable(T::Boolean),
        binaries:                   T.nilable(T::Boolean),
        require_sha:                T.nilable(T::Boolean),
        quit:                       T::Boolean,
        skip_prefetch:              T::Boolean,
        show_upgrade_summary:       T::Boolean,
        download_queue:             T.nilable(Homebrew::DownloadQueue),
        summary_upgrades:           T.nilable(T::Array[VersionChange]),
        summary_pinned:             T.nilable(T::Array[VersionChange]),
        summary_deprecated:         T.nilable(T::Array[String]),
        summary_disabled:           T.nilable(T::Array[String]),
        prefetched_errors:          T.nilable(T::Array[StandardError]),
        upgraded_casks:             T.nilable(T::Array[Cask]),
        prefetched_cask_installers: T.nilable(T::Array[Installer]),
      ).returns(T::Boolean)
    }
    def self.upgrade_casks!(
      *casks,
      args:,
      force: false,
      greedy: false,
      greedy_latest: false,
      greedy_auto_updates: false,
      dry_run: false,
      skip_cask_deps: false,
      verbose: false,
      quiet: false,
      binaries: nil,
      require_sha: nil,
      quit: true,
      skip_prefetch: false,
      show_upgrade_summary: true,
      download_queue: nil,
      summary_upgrades: nil,
      summary_pinned: nil,
      summary_deprecated: nil,
      summary_disabled: nil,
      prefetched_errors: nil,
      upgraded_casks: nil,
      prefetched_cask_installers: nil
    )
      latest_casks = T.let([], T::Array[Cask])
      outdated_casks =
        self.outdated_casks(casks, args:, greedy:, greedy_latest:, greedy_auto_updates:, force:, quiet:,
                                   summary_pinned:, summary_disabled:, latest_casks:, refresh_metadata: !dry_run)

      upgradable_casks = upgrade_pairs(outdated_casks, args:, named: casks.any?, greedy:, greedy_auto_updates:,
                                                       greedy_latest:, latest_cask_installed: latest_casks.any?)
      return false if upgradable_casks.empty?

      # Report each failure as it happens and carry on with the other casks,
      # rather than aborting the run; `ofail` still exits nonzero at the end.
      prefetched_errors&.each { |error| ofail error }
      failed = T.let(prefetched_errors.present?, T::Boolean)

      prefetched_cask_installers ||= []
      if !dry_run && !skip_prefetch
        count = upgradable_casks.size
        download_queue = prefetch_upgrades(upgradable_casks, prefetched_cask_installers, download_queue:,
                                           binaries:, verbose:, force:, skip_cask_deps:, require_sha:)
        failed = true if upgradable_casks.size < count
      end

      cask_upgrades = upgrade_summary(upgradable_casks, summary_deprecated)
      show_upgrade_summary(cask_upgrades, dry_run:) if show_upgrade_summary
      if dry_run
        summary_upgrades&.concat(cask_upgrades)
        return true
      end

      download_queue ||= Homebrew::DownloadQueue.default

      fallbacks = download_fallbacks(upgradable_casks, prefetched_cask_installers, binaries:, force:, require_sha:,
                                     skip_cask_deps:, verbose:, download_queue:)
      installers = prefetched_cask_installers + fallbacks
      ::Utils::Analytics.report_installs(casks: skip_prefetch ? fallbacks : installers)

      upgraded = upgrade_each_cask?(upgradable_casks, installers,
                                    fallbacks) do |old_cask, new_cask, index, new_cask_installer|
        upgrade_cask(
          old_cask, new_cask,
          binaries:, force:, skip_cask_deps:, verbose:,
          require_sha:, quit:, download_queue:, new_cask_installer:
        )
        summary_upgrades&.push(cask_upgrades.fetch(index))
        upgraded_casks&.push(new_cask)
      end

      upgraded && !failed
    end

    sig {
      params(upgradable_casks: T::Array[[Cask, Cask]], installers: T::Array[Installer],
             fallbacks: T::Array[Installer],
             block: T.proc.params(old: Cask, new: Cask, index: Integer, installer: T.nilable(Installer)).void)
        .returns(T::Boolean)
    }
    private_class_method def self.upgrade_each_cask?(upgradable_casks, installers, fallbacks, &block)
      failed = T.let(false, T::Boolean)
      upgradable_casks.each_with_index do |(old_cask, new_cask), index|
        new_cask_installer = installers.find { |installer| installer.cask.equal?(new_cask) }
        new_cask_installer&.check_conflicts if fallbacks.include?(new_cask_installer)
        yield old_cask, new_cask, index, new_cask_installer
      rescue => e
        ofail "#{new_cask.full_name}: #{e}"
        failed = true
        next
      end
      !failed
    end

    sig {
      params(upgradable_casks: T::Array[[Cask, Cask]], prefetched_cask_installers: T::Array[Installer],
             binaries: T.nilable(T::Boolean), force: T.nilable(T::Boolean), require_sha: T.nilable(T::Boolean),
             skip_cask_deps: T.nilable(T::Boolean), verbose: T.nilable(T::Boolean),
             download_queue: Homebrew::DownloadQueue).returns(T::Array[Installer])
    }
    private_class_method def self.download_fallbacks(upgradable_casks, prefetched_cask_installers, binaries:, force:,
                                                     require_sha:, skip_cask_deps:, verbose:, download_queue:)
      upgradable_casks.filter_map do |old_cask, new_cask|
        next if prefetched_cask_installers.any? { |installer| installer.cask.equal?(new_cask) }

        new_cask.config = new_cask.default_config.merge(old_cask.config)
        fallback_installer(new_cask, binaries:, force:, require_sha:, skip_cask_deps:, verbose:,
                           download_queue:).tap(&:download_with_checks)
      rescue
        # upgrade_cask retries a failed fallback and reports a successful retry.
        nil
      end
    end

    sig {
      params(upgradable_casks: T::Array[[Cask, Cask]], summary_deprecated: T.nilable(T::Array[String]))
        .returns(T::Array[VersionChange])
    }
    def self.upgrade_summary(upgradable_casks, summary_deprecated)
      upgradable_casks.map do |old_cask, new_cask|
        summary_deprecated << new_cask.full_name if summary_deprecated && new_cask.deprecated?
        VersionChange.new(name: new_cask.full_name, old_version: old_cask.version.to_s,
                          new_version: new_cask.version.to_s)
      end
    end
    private_class_method :upgrade_summary

    sig {
      params(upgradable_casks: T::Array[[Cask, Cask]], prefetched_cask_installers: T::Array[Installer],
             download_queue: T.nilable(Homebrew::DownloadQueue), binaries: T.nilable(T::Boolean),
             verbose: T.nilable(T::Boolean), force: T.nilable(T::Boolean), skip_cask_deps: T.nilable(T::Boolean),
             require_sha: T.nilable(T::Boolean))
        .returns(Homebrew::DownloadQueue)
    }
    def self.prefetch_upgrades(upgradable_casks, prefetched_cask_installers, download_queue:,
                               binaries:, verbose:, force:, skip_cask_deps:, require_sha:)
      created_download_queue = download_queue.nil?
      prefetch_download_queue = download_queue || Homebrew::DownloadQueue.new(pour: true)
      begin
        prefetched_cask_installers.clear
        upgradable_casks.select! do |(_, cask)|
          # These options are nilable here but `Installer.new` only accepts booleans.
          # rubocop:disable Style/DoubleNegation
          installer = Installer.new(cask, binaries: !!binaries, verbose: !!verbose, force: !!force,
                                           skip_cask_deps: !!skip_cask_deps, require_sha: !!require_sha,
                                           upgrade: true,
                                           download_queue: prefetch_download_queue, defer_fetch: true)
          # rubocop:enable Style/DoubleNegation
          begin
            installer.check_requirements
          rescue CaskError => e
            ofail e
            next false
          end

          prefetched_cask_installers << installer
          true
        end

        prefetched_cask_installers.replace(Homebrew::Install.enqueue_cask_installers(prefetched_cask_installers))
        prefetch_download_queue.fetch(heading: Homebrew::Install.combined_fetch_downloads_heading(
          cask_names: prefetched_cask_installers.map { |installer| installer.cask.full_name },
        ))
        Homebrew::Install.fetch_cask_dependencies(prefetched_cask_installers,
                                                  download_queue: prefetch_download_queue)
      ensure
        prefetch_download_queue.shutdown if created_download_queue
      end
      prefetch_download_queue
    end
    private_class_method :prefetch_upgrades
  end
end
