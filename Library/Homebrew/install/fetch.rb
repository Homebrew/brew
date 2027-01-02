# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    sig {
      params(
        formula_installers:      T::Array[FormulaInstaller],
        download_queue:          T.nilable(Homebrew::DownloadQueue),
        fetch_after_enqueue:     T::Boolean,
        shutdown_download_queue: T::Boolean,
        show_downloads_heading:  T::Boolean,
      ).returns(T::Array[FormulaInstaller])
    }
    def self.fetch_formulae(
      formula_installers,
      download_queue: nil,
      fetch_after_enqueue: true,
      shutdown_download_queue: true,
      show_downloads_heading: true
    )
      return formula_installers if formula_installers.empty?

      download_queue ||= Homebrew::DownloadQueue.new(pour: true)

      begin
        valid_formula_installers = prelude_fetch_formulae(formula_installers, download_queue:)
        # Wait on just the bottle manifests dependency resolution needs so
        # in-flight bottles are only reported under the downloads heading.
        download_queue.fetch(only: Resource::BottleManifest, heading: "Downloading bottle manifests",
                             allow_failures: true)

        [:prelude, :enqueue_fetch].each do |step|
          valid_formula_installers = select_formula_installers(valid_formula_installers, step:)
          next if step == :enqueue_fetch && !fetch_after_enqueue

          if step == :prelude
            download_queue.fetch(only: Resource::BottleManifest, heading: "Downloading bottle manifests",
                                 allow_failures: true)
          else
            heading = if show_downloads_heading
              combined_fetch_downloads_heading(formula_names: valid_formula_installers.map { |fi| fi.formula.name })
            end
            download_queue.fetch(heading:)
            valid_formula_installers = reject_failed_downloads(valid_formula_installers, download_queue:)
            Utils::Analytics.report_installs(formulae: valid_formula_installers)
          end
        end
      ensure
        download_queue.shutdown if shutdown_download_queue
      end

      valid_formula_installers
    end

    # A failed download has already been reported, so skip installing its
    # formula rather than failing a second time on the missing or known-bad
    # download, while still installing everything else.
    sig {
      params(formula_installers: T::Array[FormulaInstaller],
             download_queue:     Homebrew::DownloadQueue).returns(T::Array[FormulaInstaller])
    }
    def self.reject_failed_downloads(formula_installers, download_queue:)
      failed_full_names = unmark_failed_formulae(download_queue.failed_downloads)
      return formula_installers if failed_full_names.empty?

      formula_installers.reject { |fi| failed_full_names.include?(fi.formula.full_name) }
    end

    # A formula whose download failed must not stay marked as fetched:
    # `FormulaInstaller#enqueue_fetch` marks formulae as fetched when their
    # downloads are enqueued, so a later retry pass would otherwise skip
    # fetching entirely and install from a known-bad cached download without
    # any checksum verification (issue 23714).
    sig { params(downloadables: T::Array[Downloadable]).returns(T::Array[String]) }
    def self.unmark_failed_formulae(downloadables)
      failed_full_names = downloadables.filter_map do |downloadable|
        owner = case downloadable
        when Bottle
          downloadable.resource.owner
        when Resource
          downloadable.owner
        when Homebrew::API::SourceDownload
          downloadable.formula
        end
        owner = owner.owner if owner.is_a?(SoftwareSpec)
        owner.full_name if owner.is_a?(Formula)
      end

      FormulaInstaller.fetched.delete_if { |formula| failed_full_names.include?(formula.full_name) }
      failed_full_names
    end

    # Start bottle transfers before local checks and keep the queue for dependent downloads.
    sig {
      params(formula_installers: T::Array[FormulaInstaller], skip: T::Boolean, metadata_only: T::Boolean)
        .returns([T::Array[FormulaInstaller], T.nilable(Homebrew::DownloadQueue)])
    }
    def self.start_prelude_fetch(formula_installers, skip:, metadata_only: false)
      return [formula_installers, nil] if skip || formula_installers.empty?

      download_queue = Homebrew::DownloadQueue.new(pour: true)
      [prelude_fetch_formulae(formula_installers, download_queue:, metadata_only:), download_queue]
    end

    sig {
      params(
        formula_installers: T::Array[FormulaInstaller],
        download_queue:     Homebrew::DownloadQueue,
        metadata_only:      T::Boolean,
      ).returns(T::Array[FormulaInstaller])
    }
    def self.prelude_fetch_formulae(formula_installers, download_queue:, metadata_only: false)
      formula_installers.each do |fi|
        fi.download_queue = download_queue
      end

      # Only pass the keyword when limiting the fetch so mocks and
      # overrides expecting the historical no-argument call keep working.
      action = ->(fi) { metadata_only ? fi.prelude_fetch(metadata_only: true) : fi.prelude_fetch }
      select_formula_installers(formula_installers, action:)
    end

    sig {
      params(
        formula_installers: T::Array[FormulaInstaller],
        step:               T.nilable(Symbol),
        action:             T.nilable(T.proc.params(formula_installer: FormulaInstaller).void),
      ).returns(T::Array[FormulaInstaller])
    }
    def self.select_formula_installers(formula_installers, step: nil, action: nil)
      formula_installers.select do |fi|
        if action
          action.call(fi)
        elsif step
          fi.public_send(step)
        end
        true
      rescue CannotInstallFormulaError => e
        ofail e.message if Utils::Output.claim_warning(e.message)
        false
      rescue => e
        ofail "#{fi.formula}: #{e}"
        false
      end
    end

    sig { params(formula_installers: T::Array[FormulaInstaller], download_queue: Homebrew::DownloadQueue).returns(T::Array[FormulaInstaller]) }
    def self.enqueue_formulae(formula_installers, download_queue:)
      fetch_formulae(
        formula_installers,
        download_queue:,
        fetch_after_enqueue:     false,
        shutdown_download_queue: false,
        show_downloads_heading:  false,
      )
    end
  end
end
