# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpgradeCmd
      sig {
        params(casks: T::Array[Cask::Cask], download_queue: Homebrew::DownloadQueue,
               prefetch_names: T.nilable(T::Array[String]),
               prefetch_upgrades: T.nilable(T::Array[VersionChange]),
               prefetch_casks: T.nilable(T::Array[Cask::Cask]),
               prefetch_installers: T.nilable(T::Array[Cask::Installer]),
               prefetch_errors: T.nilable(T::Array[StandardError]))
          .returns(T::Boolean)
      }
      def prefetch_outdated_casks!(casks, download_queue:, prefetch_names: nil,
                                   prefetch_upgrades: nil, prefetch_casks: nil, prefetch_installers: nil,
                                   prefetch_errors: nil)
        return false if args.formula?

        casks = minimum_version_casks(casks, quiet: true)
        return false if minimum_version.present? && casks.empty?

        outdated_casks = Cask::Upgrade.outdated_casks(
          casks,
          args:,
          force:               args.force?,
          quiet:               true,
          greedy:              args.greedy?,
          greedy_latest:       args.greedy_latest?,
          greedy_auto_updates: args.greedy_auto_updates?,
          summary_pinned:      final_upgrade_summary.pinned_casks,
          refresh_metadata:    true,
        )
        return true if outdated_casks.empty?

        outdated_casks = outdated_casks.reject(&:manual_installer?)
        return false if outdated_casks.empty?

        require "cask/installer"
        fetchable_cask_installers = outdated_casks.filter_map do |cask|
          installer = Cask::Installer.new(
            cask,
            binaries:       args.binaries?,
            verbose:        args.verbose?,
            force:          args.force?,
            skip_cask_deps: args.skip_cask_deps?,
            require_sha:    args.cask_require_sha?,
            upgrade:        true,
            download_queue:,
            defer_fetch:    true,
          )
          begin
            installer.check_requirements
          rescue Cask::CaskError => e
            prefetch_errors&.push(e)
            next
          end

          installer
        end
        return prefetch_errors.present? if fetchable_cask_installers.empty?

        valid_cask_installers = Install.enqueue_cask_installers(fetchable_cask_installers)
        valid_casks = valid_cask_installers.map(&:cask)
        prefetch_installers&.replace(valid_cask_installers)
        prefetch_casks&.replace(valid_casks)
        record_prefetched_upgrades(prefetch_names, prefetch_upgrades, valid_casks)
        true
      rescue => e
        ofail e
        false
      end

      sig {
        params(casks: T::Array[Cask::Cask], skip_prefetch: T::Boolean, show_upgrade_summary: T::Boolean,
               dry_run: T::Boolean,
               download_queue: T.nilable(Homebrew::DownloadQueue),
               prefetched_cask_errors: T.nilable(T::Array[StandardError]),
               prefetched_cask_installers: T.nilable(T::Array[Cask::Installer]))
          .returns(T::Boolean)
      }
      def upgrade_outdated_casks!(casks, skip_prefetch: false, show_upgrade_summary: true,
                                  dry_run: args.dry_run?,
                                  download_queue: nil, prefetched_cask_errors: nil,
                                  prefetched_cask_installers: nil)
        return false if args.formula?

        quiet = args.quiet? || (dry_run && !args.dry_run?)
        casks = minimum_version_casks(casks, quiet:)
        return false if minimum_version.present? && casks.empty?

        if skip_prefetch && casks.empty?
          prefetched_cask_errors&.each { |error| ofail error }
          return false
        end

        Cask::Upgrade.upgrade_casks!(
          *casks,
          force:                      args.force?,
          greedy:                     args.greedy?,
          greedy_latest:              args.greedy_latest?,
          greedy_auto_updates:        args.greedy_auto_updates?,
          dry_run:,
          binaries:                   args.binaries?,
          require_sha:                args.cask_require_sha?,
          skip_cask_deps:             args.skip_cask_deps?,
          quit:                       !args.no_quit?,
          verbose:                    args.verbose?,
          quiet:,
          skip_prefetch:,
          show_upgrade_summary:,
          download_queue:,
          summary_upgrades:           final_upgrade_summary.version_changes,
          summary_pinned:             final_upgrade_summary.pinned_casks,
          summary_deprecated:         final_upgrade_summary.deprecated,
          summary_disabled:           final_upgrade_summary.disabled,
          prefetched_errors:          prefetched_cask_errors,
          upgraded_casks:             @upgraded_casks,
          prefetched_cask_installers:,
          args:,
        )
      rescue => e
        ofail e
        false
      end

      private

      sig {
        params(prefetch_names: T.nilable(T::Array[String]), prefetch_upgrades: T.nilable(T::Array[VersionChange]),
               valid_casks: T::Array[Cask::Cask])
          .void
      }
      def record_prefetched_upgrades(prefetch_names, prefetch_upgrades, valid_casks)
        prefetch_names&.replace(valid_casks.map(&:full_name))
        prefetch_upgrades&.replace(
          valid_casks.map do |cask|
            VersionChange.new(name: cask.full_name, old_version: cask.installed_version.to_s,
                              new_version: cask.version.to_s)
          end,
        )
      end
    end
  end
end
