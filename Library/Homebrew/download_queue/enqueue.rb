# typed: strict
# frozen_string_literal: true

module Homebrew
  class DownloadQueue
    sig { params(downloadable: Downloadable, check_attestation: T::Boolean, stage: T::Boolean).void }
    def enqueue(downloadable, check_attestation: false, stage: pour)
      @cancelled.make_false
      download_key = downloadable.download_key

      # Equal downloads can have different names, so each needs its own symlink.
      targets = @symlink_targets[download_key] ||= Set.new.compare_by_identity
      targets << downloadable

      queued = @downloads_by_location.key?(download_key)
      download = @downloads_by_location[download_key] ||= Concurrent::Promises.future_on(
        pool, RetryableDownload.new(downloadable, tries:),
        @cancelled, force, quiet
      ) do |download, cancelled, force, quiet|
        with_active_thread do
          raise CancelledDownloadError if cancelled.true?

          download.clear_cache if force
          if !force && downloadable.downloaded_and_valid?
            downloaded_path = downloadable.cached_download
            create_symlinks_for_shared_download(download_key, downloaded_path)
            next downloaded_path
          end

          downloaded_path = download.fetch(quiet:)
          raise CancelledDownloadError if cancelled.true?

          create_symlinks_for_shared_download(download_key, downloaded_path)
          downloaded_path
        end
      end
      if check_attestation && !queued && downloadable.is_a?(Bottle)
        download = @downloads_by_location[download_key] = verify_bottle_download(downloadable, download)
      end

      # The first download to share a file verifies it as part of fetching it.
      verified_separately = queued && !downloadable.eql?(targets.first)
      download = verify_shared_download(download, downloadable, download_key, verified_separately:) if queued

      downloads[downloadable] = if stage
        stage_queued_download(downloadable, download, verified_separately:)
      else
        download
      end
      # Queued staging verifies its own copy of the download, so keep its result rather than the raw one.
      @verification_results[downloadable] = downloads.fetch(downloadable)
    end

    private

    sig {
      params(download: Concurrent::Promises::Future, downloadable: Downloadable, download_key: Pathname,
             verified_separately: T::Boolean)
        .returns(Concurrent::Promises::Future)
    }
    def verify_shared_download(download, downloadable, download_key, verified_separately:)
      download.then_on(pool) do |downloaded_path|
        with_active_thread do
          raise CancelledDownloadError if @cancelled.true?

          downloadable.verify_download_integrity(downloaded_path) if verified_separately
          # The shared file may have been symlinked before this download was queued.
          create_symlinks_for_shared_download(download_key, downloaded_path)
          downloaded_path
        end
      end
    end

    sig {
      params(downloadable: Downloadable, download: Concurrent::Promises::Future, verified_separately: T::Boolean)
        .returns(Concurrent::Promises::Future)
    }
    def stage_queued_download(downloadable, download, verified_separately:)
      stage_download = lambda do
        download.then_on(
          pool, downloadable, pour, @cancelled
        ) do |downloaded_path, queued_downloadable, queue_pour, cancelled|
          with_active_thread do
            raise CancelledDownloadError if cancelled.true?

            if queued_downloadable.stage_from_download_queue?(downloaded_path, pour: queue_pour)
              queued_downloadable.extracting!
              queued_downloadable.stage_from_download_queue(downloaded_path, pour: queue_pour)
              queued_downloadable.downloaded!
            end
            downloaded_path
          end
        end
      end

      if (staged_location = downloadable.staged_path_from_download_queue)
        staged_download = @staged_downloads_by_location[staged_location] ||= stage_download.call
        # The staged download may be another one's, so this one's verification must succeed too.
        if verified_separately
          download.then_on(pool) { staged_download }.flat
        else
          staged_download
        end
      else
        stage_download.call
      end
    end

    sig { params(downloadable: Bottle, download: Concurrent::Promises::Future).returns(Concurrent::Promises::Future) }
    def verify_bottle_download(downloadable, download)
      # The bottle is verified once it and the manifest that holds its attestation are both
      # downloaded. The manifest is fetched beside the bottle.
      manifest = downloadable.github_packages_manifest_resource
      manifest_download = if manifest && !manifest.downloaded_and_valid?
        enqueue(manifest, stage: false)
        @downloads_by_location.fetch(manifest.download_key)
      else
        Concurrent::Promises.fulfilled_future(nil)
      end
      attestation_manifest = manifest_download.then_on(pool) do
        with_active_thread do
          raise CancelledDownloadError if @cancelled.true?

          # An index only lists the bottle's own manifest; the JSON API names it, so it is already there.
          platform_manifest = downloadable.github_packages_platform_manifest_resource
          if platform_manifest && !platform_manifest.downloaded_and_valid?
            RetryableDownload.new(platform_manifest, tries:).fetch(quiet:)
          end
        end
      end
      # Reported as the manifest's failure and not the bottle's, whose download is left alone.
      attestation_manifest = attestation_manifest.rescue_on(pool) do |error|
        # Only a bottle of a tap that attests has to have an attestation, so that of
        # another tap installs without one when it or its index cannot be fetched.
        next if error.is_a?(DownloadError) && !Homebrew::Attestation.attesting_tap?(downloadable)

        raise(error.is_a?(ChecksumMismatchError) ? Resource::BottleManifest::Error.new(error.message) : error)
      end
      verified_download = download.then_on(pool) do |downloaded_path|
        attestation_manifest.then_on(pool) do
          with_active_thread do
            raise CancelledDownloadError if @cancelled.true?

            downloadable.verifying!
            Utils::Attestation.check_attestation(downloadable, quiet: true)
            downloadable.verified!
            downloaded_path
          end
        end
      end
      verified_download.flat
    end
  end
end
