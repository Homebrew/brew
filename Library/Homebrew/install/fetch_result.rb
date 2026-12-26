# typed: strict
# frozen_string_literal: true

require "formula_installer"
require "cask/installer"

module Homebrew
  module Install
    # Installers retained after the combined formula and cask download phase.
    class FetchResult < T::Struct
      const :formula_installers, T::Array[FormulaInstaller]
      const :dependent_formula_installers, T::Array[FormulaInstaller]
      const :cask_installers, T::Array[Cask::Installer]

      # Fetch formulae and casks together, retaining only successful downloads.
      sig {
        params(
          formulae_installer: T::Array[FormulaInstaller], dependent_formulae_installer: T::Array[FormulaInstaller],
          fetch_casks: T::Array[Cask::Cask], download_queue: Homebrew::DownloadQueue,
          failed_casks: T::Array[Cask::Cask], prefetched_cask_installers: T::Array[Cask::Installer],
          default_heading: T.nilable(String), build_cask_installer: T.proc.params(cask: Cask::Cask).returns(Cask::Installer)
        ).returns(FetchResult)
      }
      def self.fetch(formulae_installer, dependent_formulae_installer, fetch_casks, download_queue:,
                     failed_casks: [], prefetched_cask_installers: [], default_heading: nil, &build_cask_installer)
        all_formulae_installer = Install.enqueue_formulae(
          (formulae_installer + dependent_formulae_installer).uniq { |fi| fi.formula.full_name },
          download_queue:,
        )

        if fetch_casks.any?
          prefetched_cask_installers = fetch_casks.map(&build_cask_installer)

          prefetched_cask_installers = Install.enqueue_cask_installers(
            prefetched_cask_installers,
            failed_casks:,
          )
        end

        download_queue.fetch(heading: Install.combined_fetch_downloads_heading(
          formula_names: all_formulae_installer.map { |fi| fi.formula.name },
          cask_names:    fetch_casks.map(&:full_name),
        ) || default_heading)
        if fetch_casks.any?
          # Fetching cask dependencies starts a new list of download failures.
          all_formulae_installer = Install.reject_failed_downloads(all_formulae_installer, download_queue:)
          Install.fetch_cask_dependencies(prefetched_cask_installers, download_queue:)
        end
        # Install everything that did download, rather than aborting the
        # whole run; the failures above still exit nonzero at the end.
        all_formulae_installer = Install.reject_failed_downloads(all_formulae_installer, download_queue:)
        new(
          formula_installers:           formulae_installer & all_formulae_installer,
          dependent_formula_installers: dependent_formulae_installer & all_formulae_installer,
          cask_installers:              prefetched_cask_installers,
        )
      ensure
        download_queue.shutdown
      end
    end
  end
end
