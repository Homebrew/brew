# typed: strict
# frozen_string_literal: true

module Homebrew
  class DownloadQueue
    private

    sig { params(download_key: Pathname, downloaded_path: Pathname).void }
    def create_symlinks_for_shared_download(download_key, downloaded_path)
      # Copy the set, as `enqueue` can add to it while it is being iterated over.
      targets = @symlink_targets.fetch(download_key, Set.new).to_a
      @symlink_mutex.synchronize do
        targets.each do |target|
          downloader = target.downloader
          next unless downloader.is_a?(AbstractFileDownloadStrategy)

          symlink_location = downloader.symlink_location
          next if symlink_location.symlink? && symlink_location.exist?

          downloader.create_symlink_to_cached_download(downloaded_path)
        end
      end
    end

    sig { params(downloadable: Downloadable, exception: T.nilable(Exception)).returns(T::Boolean) }
    def bottle_manifest_error?(downloadable, exception)
      return false if exception.nil?

      downloadable.is_a?(Resource::BottleManifest) || exception.is_a?(Resource::BottleManifest::Error)
    end

    # Deferred so a multi-row failure can't desync the redraw's one-row-per-line cursor maths.
    sig { params(block: T.proc.void).void }
    def report_or_defer_failure(&block)
      if tty_with_cursor_move_support?
        @deferred_failure_messages << block
      else
        yield
      end
    end

    sig { type_parameters(:U).params(_block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U)) }
    def with_active_thread(&_block)
      @active_threads.add(Thread.current)
      yield
    rescue Interrupt
      raise CancelledDownloadError
    ensure
      @active_threads.delete(Thread.current)
    end

    sig { void }
    def cancel
      # Signal cooperative cancellation and interrupt any active worker threads.
      # Raising Interrupt on the thread triggers the existing rescue Interrupt in
      # system_command.rb which sends SIGINT to the curl subprocess directly.
      # Only do this once: `shutdown` can follow a cancelled `fetch`, and a second
      # `Interrupt` would cut short the workers' cleanup (e.g. stopping curl).
      return unless @cancelled.make_true

      @active_threads.each { |thread| thread.raise(Interrupt) }
    end

    sig { params(downloadable: Downloadable).void }
    def unlink_cached_download(downloadable)
      download_key = downloadable.download_key
      # The first download to share a file verifies it before the others do.
      verified_download = @symlink_targets[download_key]&.first if @downloads_by_location[download_key]&.fulfilled?
      return if verified_download && verified_download.checksum != downloadable.checksum

      cached_download = downloadable.cached_download
      cached_download.unlink if cached_download.exist?
    end

    # Matches the parallel-mode ✘ report for failures the serial path
    # tolerates instead of raising.
    sig { params(downloadable: Downloadable).void }
    def report_tolerated_failure(downloadable)
      status = download_status(:rejected)
      $stderr.puts "#{status} #{downloadable.download_queue_message}"
    end

    sig {
      params(fetchable_downloads: T::Hash[Downloadable, Concurrent::Promises::Future], allow_failures: T::Boolean).void
    }
    def wait_for_downloads(fetchable_downloads, allow_failures:)
      fetchable_downloads.each do |downloadable, promise|
        promise.wait!
      rescue CancelledDownloadError
        next
      rescue ChecksumMismatchError => e
        if allow_failures
          report_tolerated_failure(downloadable)
        else
          @failed_downloads << downloadable
          actual_message, expected_message = align_checksum_mismatch_message(downloadable.download_queue_message)
          ofail "#{actual_message} #{e.expected}"
          puts "#{expected_message} #{e.actual}"
        end
        # Remove the known-bad download so it cannot be reused.
        unlink_cached_download(downloadable)
      rescue
        raise unless allow_failures

        report_tolerated_failure(downloadable)
      end
    end
  end
end
