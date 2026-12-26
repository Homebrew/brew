# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class InstallCmd
      # Check tool availability and warn about unsupported source builds.
      sig { params(formulae: T::Array[Formula]).void }
      def check_build_flags(formulae)
        build_flags = []
        build_flags << "--HEAD" if args.HEAD?
        build_flags << "--build-bottle" if args.build_bottle?
        build_flags << "--build-from-source" if args.build_from_source?

        return if build_flags.empty?

        unless DevelopmentTools.installed?
          raise BuildFlagsError.new(build_flags, bottled: formulae.all?(&:bottled?))
        end

        Install.warn_on_build_from_source
      end

      # Fetch the shared install plan and retain only formulae whose downloads succeeded.
      sig {
        params(
          formulae_installer: T::Array[FormulaInstaller], dependent_formulae_installer: T::Array[FormulaInstaller],
          fetch_casks: T::Array[Cask::Cask], upgrade_casks: T::Array[Cask::Cask], failed_casks: T::Array[Cask::Cask],
          download_queue: Homebrew::DownloadQueue, installed_on_request: T::Boolean,
          prefetched_cask_installers: T::Array[Cask::Installer]
        ).returns(Install::FetchResult)
      }
      def fetch_installers(formulae_installer, dependent_formulae_installer, fetch_casks, upgrade_casks, failed_casks,
                           download_queue:, installed_on_request:, prefetched_cask_installers: [])
        Install::FetchResult.fetch(formulae_installer, dependent_formulae_installer, fetch_casks,
                                   download_queue:, failed_casks:, prefetched_cask_installers:,
                                   default_heading: "Fetching dependency downloads") do |cask|
          Cask::Installer.new(
            cask,
            adopt:                args.adopt?,
            binaries:             args.binaries?,
            verbose:              args.verbose?,
            force:                args.force?,
            quiet:                args.quiet?,
            skip_cask_deps:       args.skip_cask_deps?,
            require_sha:          args.cask_require_sha?,
            upgrade:              upgrade_casks.include?(cask),
            download_queue:,
            defer_fetch:          true,
            installed_on_request:,
          )
        end
      end

      # Install downloaded casks and collect upgrades for the final summary.
      sig {
        params(
          new_casks: T::Array[Cask::Cask], installed_casks: T::Array[Cask::Cask], failed_casks: T::Array[Cask::Cask],
          prefetched_cask_installers: T::Array[Cask::Installer],
          cask_upgrade_summary: T::Array[VersionChange], installed_on_request: T::Boolean
        ).returns(T::Array[Cask::Cask])
      }
      def install_casks(new_casks, installed_casks, failed_casks, prefetched_cask_installers, cask_upgrade_summary,
                        installed_on_request:)
        installed_or_upgraded_casks = T.let([], T::Array[Cask::Cask])
        new_casks.each do |cask|
          next if failed_casks.any? { |failed_cask| failed_cask.equal?(cask) }

          # An earlier cask in this command may have installed this one as its dependency.
          if cask.installed?
            installed_casks << cask
            next
          end

          installer = prefetched_cask_installers.find { |candidate| candidate.cask.equal?(cask) }
          installer ||= Cask::Installer.new(
            cask,
            adopt:                args.adopt?,
            binaries:             args.binaries?,
            force:                args.force?,
            quiet:                args.quiet?,
            require_sha:          args.cask_require_sha?,
            skip_cask_deps:       args.skip_cask_deps?,
            verbose:              args.verbose?,
            installed_on_request:,
          ).tap do |fallback|
            fallback.download_with_checks
            Utils::Analytics.report_installs(casks: [fallback])
          end
          installer.install
          installed_or_upgraded_casks << cask
        rescue => e
          ofail "#{cask.full_name}: #{e}"
        end

        installed_casks_to_upgrade = installed_casks.reject do |cask|
          failed_casks.any? { |failed_cask| failed_cask.equal?(cask) }
        end
        if !Homebrew::EnvConfig.no_install_upgrade? && installed_casks_to_upgrade.any?
          begin
            Cask::Upgrade.upgrade_casks!(
              *installed_casks_to_upgrade,
              force:                      args.force?,
              dry_run:                    args.dry_run?,
              binaries:                   args.binaries?,
              require_sha:                args.cask_require_sha?,
              skip_cask_deps:             args.skip_cask_deps?,
              verbose:                    args.verbose?,
              quiet:                      args.quiet?,
              skip_prefetch:              true,
              show_upgrade_summary:       false,
              summary_upgrades:           cask_upgrade_summary,
              upgraded_casks:             installed_or_upgraded_casks,
              prefetched_cask_installers:,
              args:,
            )
          rescue => e
            ofail e
          end
        end

        installed_or_upgraded_casks
      end
    end
  end
end
