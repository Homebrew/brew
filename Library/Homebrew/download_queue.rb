# typed: strict
# frozen_string_literal: true

require "downloadable"
require "concurrent/promises"
require "concurrent/executors"
require "concurrent/atomic/atomic_boolean"
require "concurrent/atomic/event"
require "retryable_download"
require "concurrent/set"
require "resource"
require "utils/output"

module Homebrew
  # Raised when a download is cancelled cooperatively.
  class CancelledDownloadError < StandardError; end

  # Manages a queue of concurrent downloads with cooperative cancellation support.
  class DownloadQueue
    include Utils::Output::Mixin

    sig { params(retries: Integer, force: T::Boolean, pour: T::Boolean).void }
    def initialize(retries: 1, force: false, pour: false)
      @concurrency = T.let(EnvConfig.download_concurrency, Integer)
      quiet = @concurrency > 1
      @quiet = T.let(quiet, T::Boolean)
      tries = retries + 1
      @tries = T.let(tries, Integer)
      @force = force
      @pour = pour
      @pool = T.let(Concurrent::FixedThreadPool.new(concurrency), Concurrent::FixedThreadPool)
      @tty = T.let($stdout.tty?, T::Boolean)
      dumb_tty = ENV["TERM"] == "dumb"
      @dumb_tty = T.let(dumb_tty, T::Boolean)
      @spinner = T.let(nil, T.nilable(Spinner))
      @symlink_targets = T.let({}, T::Hash[Pathname, T::Set[Downloadable]])
      @symlink_mutex = T.let(Thread::Mutex.new, Thread::Mutex)
      @downloads_by_location = T.let({}, T::Hash[Pathname, Concurrent::Promises::Future])
      @verification_results = T.let({}, T::Hash[Downloadable, Concurrent::Promises::Future])
      @staged_downloads_by_location = T.let({}, T::Hash[Pathname, Concurrent::Promises::Future])
      @cancelled = T.let(Concurrent::AtomicBoolean.new(false), Concurrent::AtomicBoolean)
      @active_threads = T.let(Concurrent::Set.new, Concurrent::Set)
      @failed_downloads = T.let([], T::Array[Downloadable])
      @deferred_failure_messages = T.let([], T::Array[T.proc.void])
    end

    sig {
      params(
        downloadable:      Downloadable,
        check_attestation: T::Boolean,
        stage:             T::Boolean,
      ).void
    }
    def enqueue(downloadable, check_attestation: false, stage: pour)
      @cancelled.make_false
      download_key = downloadable.download_key

      # Equal downloads can have different names, so each needs its own symlink.
      @symlink_targets[download_key] ||= Set.new.compare_by_identity
      targets = @symlink_targets.fetch(download_key)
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
        # The bottle is verified once it and the manifest that holds its attestation are both
        # downloaded. The manifest is fetched beside the bottle.
        bottle = downloadable
        manifest = bottle.github_packages_manifest_resource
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
            platform_manifest = bottle.github_packages_platform_manifest_resource
            if platform_manifest && !platform_manifest.downloaded_and_valid?
              RetryableDownload.new(platform_manifest, tries:).fetch(quiet:)
            end
          rescue DownloadError
            # Only a bottle of a tap that attests has to have an attestation, so
            # that of another tap installs without one that cannot be fetched.
            raise if Homebrew::Attestation.attesting_tap?(bottle)
          end
        end
        # Reported as the manifest's failure and not the bottle's, whose download is left alone.
        attestation_manifest = attestation_manifest.rescue_on(pool) do |error|
          raise(error.is_a?(ChecksumMismatchError) ? Resource::BottleManifest::Error.new(error.message) : error)
        end
        verified_download = download.then_on(pool) do |downloaded_path|
          attestation_manifest.then_on(pool) do
            with_active_thread do
              raise CancelledDownloadError if @cancelled.true?

              bottle.verifying!
              Utils::Attestation.check_attestation(bottle, quiet: true)
              bottle.verified!
              downloaded_path
            end
          end
        end
        download = @downloads_by_location[download_key] = verified_download.flat
      end

      # The first download to share a file verifies it as part of fetching it.
      verified_separately = queued && !downloadable.eql?(targets.first)
      if queued
        download = download.then_on(pool) do |downloaded_path|
          with_active_thread do
            raise CancelledDownloadError if @cancelled.true?

            downloadable.verify_download_integrity(downloaded_path) if verified_separately
            # The shared file may have been symlinked before this download was queued.
            create_symlinks_for_shared_download(download_key, downloaded_path)
            downloaded_path
          end
        end
      end

      downloads[downloadable] = if stage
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
      else
        download
      end
      # Queued staging verifies its own copy of the download, so keep its result rather than the raw one.
      @verification_results[downloadable] = downloads.fetch(downloadable)
    end

    sig { params(heading: String).void }
    def print_heading(heading)
      if tty
        oh1 heading, truncate: false
        $stdout.flush
      else
        # Keep the heading off parsed stdout (e.g. `brew info --json | jq`)
        # and on the same stream as the non-TTY report lines below.
        $stderr.puts oh1_title(heading, truncate: false)
      end
    end

    # Waits for and reports queued downloads. With `only:`, limits that to
    # downloadables of the given class, leaving the rest enqueued and
    # unreported for a later fetch, e.g. so dependency resolution can wait
    # on bottle manifests without reporting in-flight bottles before their
    # downloads heading has been printed. A `heading:` is printed only when
    # there is something to report, so every report gets a heading and empty
    # fetches stay silent. With `allow_failures:`, failures are still
    # reported with a ✘ line but neither raise nor mark the fetch or run
    # as failed, for metadata prefetches such as the bottle manifest of a
    # version whose bottle has not been published yet, where dependency
    # resolution just falls back to a full install. Known-bad cached files
    # from checksum mismatches are always removed, tolerated or not, so
    # they can never be reused or staged. With `verbose:`, print
    # the paths of successful downloads once progress reporting has finished.
    sig {
      params(only: T.nilable(T::Class[Downloadable]), heading: T.nilable(String),
             allow_failures: T::Boolean, verbose: T::Boolean).void
    }
    def fetch(only: nil, heading: nil, allow_failures: false, verbose: false)
      @failed_downloads = []
      @deferred_failure_messages = []
      context_before_fetch = Context.current
      fetchable_downloads = downloads
      fetchable_downloads = downloads.select { |downloadable, _| downloadable.is_a?(only) } if only
      return if fetchable_downloads.empty?

      print_heading(heading) if heading

      if concurrency == 1
        fetchable_downloads.each do |downloadable, promise|
          promise.wait!
        rescue CancelledDownloadError
          next
        rescue ChecksumMismatchError => e
          if allow_failures
            report_tolerated_failure(downloadable)
            # Remove the known-bad download so it cannot be reused.
            unlink_cached_download(downloadable)
            next
          end

          @failed_downloads << downloadable
          actual_message, expected_message = align_checksum_mismatch_message(downloadable.download_queue_message)
          ofail "#{actual_message} #{e.expected}"
          puts "#{expected_message} #{e.actual}"
          # Remove the known-bad download so it can never be staged later.
          unlink_cached_download(downloadable)
        rescue
          raise unless allow_failures

          report_tolerated_failure(downloadable)
        end

        return
      end

      message_length_max = fetchable_downloads.each_key.map { it.download_queue_message.length }.max || 0
      remaining_downloads = fetchable_downloads.dup.to_a
      previous_pending_line_count = 0
      max_lines = [concurrency, Tty.height].min

      resolution = Concurrent::Event.new
      fetchable_downloads.each_value { |future| future.on_resolution! { resolution.set } }

      # `WINCH` is `SIGWINCH` (window change), which Ruby names without the
      # `SIG` prefix. The kernel sends it to the foreground process group
      # when the terminal is resized. Without this handler `Tty.width` keeps
      # the width brew started with, so progress lines wrap after the
      # terminal narrows and the redraw, which moves the cursor up by lines
      # rather than rows, starts lower each time. `Tty.size_stale!` only
      # marks the cached size as stale so it is safe to call from a handler.
      trap(:WINCH) { Tty.size_stale! }
      frame_width = Tty.width if tty_with_cursor_move_support?
      begin
        stdout_print_and_flush_if_tty "#{Tty.hide_cursor}#{Tty.disable_line_wrap}"

        until remaining_downloads.empty?
          begin
            stdout_print_and_flush_if_tty Tty.begin_synchronized_update
            # Terminals rewrap the frame already on screen when their width
            # changes, so clear any rows the next frame won't overwrite.
            if frame_width && (width = Tty.width) && width != frame_width && (frame_width = width)
              stdout_print_and_flush Tty.clear_to_end_of_screen
            end

            finished_downloads, remaining_downloads = remaining_downloads.partition do |_, future|
              future.resolved?
            end

            finished_downloads.each do |downloadable, future|
              previous_pending_line_count -= 1
              output_message(downloadable, future, message_length_max, newline: "\n", finished: true, allow_failures:)
              stdout_print_and_flush_if_tty Tty.clear_to_end
            end

            previous_pending_line_count = 0
            remaining_downloads.each_with_index do |(downloadable, future), i|
              break if previous_pending_line_count >= max_lines

              newline = "\n" if i != max_lines - 1 && i != remaining_downloads.count - 1
              previous_pending_line_count += output_message(downloadable, future, message_length_max,
                                                            newline:, finished: false, allow_failures:)
            end

            if (previous_pending_line_count - 1).zero?
              stdout_print_and_flush_if_tty Tty.move_cursor_beginning
            elsif previous_pending_line_count.positive?
              stdout_print_and_flush_if_tty Tty.move_cursor_up_beginning(previous_pending_line_count - 1)
            end

            stdout_print_and_flush_if_tty Tty.end_synchronized_update

            next if remaining_downloads.empty?

            resolution.reset
            # A download may resolve between the partition above and this
            # reset: re-check before waiting to avoid a lost wakeup.
            next if remaining_downloads.any? { |_, future| future.resolved? }

            # Wake as soon as any download resolves; the timeout only sets
            # the redraw cadence for spinner and progress bars on TTYs.
            resolution.wait(tty_with_cursor_move_support? ? 0.05 : 1)
          # `Interrupt` inherits from `Exception`, so rescue it to restore the TTY.
          rescue Exception # rubocop:disable Lint/RescueException
            if previous_pending_line_count.positive?
              stdout_print_and_flush_if_tty Tty.move_cursor_down(previous_pending_line_count - 1)
            end

            raise
          end
        end
      ensure
        stdout_print_and_flush_if_tty Tty.end_synchronized_update
        stdout_print_and_flush_if_tty "#{Tty.restore_line_wrap}#{Tty.show_cursor}"
        @deferred_failure_messages.each(&:call)
      end
    # `Interrupt` inherits from `Exception`, so rescue it to cancel active workers
    # even when it arrives before fetch setup completes.
    rescue Exception # rubocop:disable Lint/RescueException
      cancel
      raise
    ensure
      # Restore the pre-parallel fetch context to avoid quiet state bleeding out
      # from threads, and clear queue state even when a fatal download error
      # aborts the fetch above.
      Context.current = context_before_fetch if context_before_fetch

      locations = if verbose && fetchable_downloads
        fetchable_downloads.each_value.filter_map { |future| future.value if future.fulfilled? }.uniq
      end

      if only
        # Keep unfetched downloads (and their location dedup entries) queued
        # for the next fetch.
        fetchable_downloads.each_key { |downloadable| downloads.delete(downloadable) }
        fetched_staging = fetchable_downloads.each_value.to_set
        @staged_downloads_by_location.delete_if { |_, future| fetched_staging.include?(future) }
      else
        downloads.clear
        @downloads_by_location.clear
        @staged_downloads_by_location.clear
        @symlink_targets.clear
      end

      ohai "Download locations", *locations if locations.present?
    end

    # The downloadables that failed in the last `fetch`, so callers can retry
    # or skip only the packages that were actually affected.
    sig { returns(T::Array[Downloadable]) }
    attr_reader :failed_downloads

    # Keep the outcome of queued staging and downloads available after fetch drains the queue.
    sig { params(downloadable: Downloadable).returns(T::Boolean) }
    def downloaded_and_verified?(downloadable)
      result = @verification_results[downloadable]
      return downloadable.downloaded_and_valid? unless result

      # An interrupted fetch may have dropped an unresolved future.
      result.wait if @downloads_by_location.key?(downloadable.download_key)
      result.fulfilled?
    end

    sig { params(message: String).void }
    def stdout_print_and_flush_if_tty(message)
      stdout_print_and_flush(message) if tty_with_cursor_move_support?
    end

    sig { params(message: String).void }
    def stdout_print_and_flush(message)
      $stdout.print(message)
      $stdout.flush
    end

    sig { void }
    def shutdown
      # `fetch` is what waits for downloads. Callers get here from `ensure`, so an
      # exception raised between `enqueue` and `fetch` (e.g. `Interrupt`) arrives with
      # downloads still running: stop them rather than letting the pool finish them first.
      # Ask the pool rather than `downloads`: an interrupted `enqueue` may have scheduled
      # a download without recording it anywhere yet.
      cancel if pool.completed_task_count < pool.scheduled_task_count
      pool.shutdown
      pool.wait_for_termination
    end

    sig { returns(T::Hash[Downloadable, Concurrent::Promises::Future]) }
    def downloads
      @downloads ||= T.let({}, T.nilable(T::Hash[Downloadable, Concurrent::Promises::Future]))
    end

    sig { returns(DownloadQueue) }
    def self.default
      @default ||= T.let(DownloadQueue.new, T.nilable(DownloadQueue))
    end

    sig { void }
    def self.reset_default
      # Skip `shutdown` for a leaked RSpec double, which cannot receive
      # messages outside the per-example rspec-mocks lifecycle.
      @default.shutdown if @default.is_a?(DownloadQueue)
      @default = nil
    end

    sig { void }
    def self.shutdown_default
      @default&.shutdown
    end

    private

    sig {
      params(downloadable: Downloadable, future: Concurrent::Promises::Future, message_length_max: Integer,
             newline: T.nilable(String), finished: T::Boolean, allow_failures: T::Boolean)
        .returns(Integer)
    }
    def output_message(downloadable, future, message_length_max, newline:, finished:, allow_failures:)
      status = download_status(future.state)
      exception = future.reason if future.rejected?
      return 1 if exception.is_a?(CancelledDownloadError)

      message = downloadable.download_queue_message
      if tty_with_cursor_move_support?
        message = message_with_progress(downloadable, future, message, message_length_max)
        stdout_print_and_flush "\r#{status} #{message}#{Tty.clear_to_end}#{newline}"
      elsif finished
        $stderr.puts "#{status} #{message}"
      end
      # A download can finish while its pending row is drawn. The next redraw reports it.
      return 1 unless finished

      if future.rejected? && allow_failures
        # Remove known-bad downloads so they cannot be reused, while
        # staying non-fatal for tolerated metadata prefetches.
        unlink_cached_download(downloadable) if exception.is_a?(ChecksumMismatchError)
      elsif future.rejected?
        if exception.is_a?(ChecksumMismatchError)
          @failed_downloads << downloadable
          actual_message, expected_message =
            align_checksum_mismatch_message(downloadable.download_queue_message)

          report_or_defer_failure do
            ofail "#{actual_message} #{exception.expected}"
            puts "#{expected_message} #{exception.actual}"
          end
          # Remove the known-bad download so it can never be staged later.
          unlink_cached_download(downloadable)
        elsif exception.is_a?(CannotInstallFormulaError) || bottle_manifest_error?(downloadable, exception)
          # Fatal: unlike a missing blob (which then fails to stage), a
          # stale blob would still pour without the manifest tab that
          # drives relocation, so abort rather than stage a broken keg.
          unlink_cached_download(downloadable) if exception.is_a?(CannotInstallFormulaError)
          raise exception
        else
          failure_message = if exception.is_a?(DownloadError) && exception.cause.is_a?(ErrorDuringExecution)
            cause = T.cast(exception.cause, ErrorDuringExecution)
            "#{cause.stderr.presence}#{cause.message}"
          else
            future.reason.to_s
          end
          @failed_downloads << downloadable
          report_or_defer_failure { ofail failure_message }
        end
      end

      1
    end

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

    sig { returns(Concurrent::FixedThreadPool) }
    attr_reader :pool

    sig { returns(Integer) }
    attr_reader :concurrency

    sig { returns(Integer) }
    attr_reader :tries

    sig { returns(T::Boolean) }
    attr_reader :force

    sig { returns(T::Boolean) }
    attr_reader :quiet

    sig { returns(T::Boolean) }
    attr_reader :pour

    sig { returns(T::Boolean) }
    attr_reader :tty

    sig { returns(T::Boolean) }
    def tty_with_cursor_move_support?
      tty && !@dumb_tty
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

    sig { params(state: Symbol).returns(T.nilable(String)) }
    def download_status(state)
      case state
      when :fulfilled
        if tty
          "#{Tty.green}✔︎#{Tty.reset}"
        else
          "✔︎"
        end
      when :rejected
        if tty
          "#{Tty.red}✘#{Tty.reset}"
        else
          "✘"
        end
      when :pending, :processing
        "#{Tty.blue}#{spinner}#{Tty.reset}" if tty_with_cursor_move_support?
      else
        raise state.to_s
      end
    end

    sig { params(downloadable_message: String).returns([String, String]) }
    def align_checksum_mismatch_message(downloadable_message)
      actual_checksum_output = "#{downloadable_message} reports different checksum:"
      expected_checksum_output = "SHA-256 checksum of downloaded file:"

      # `.max` returns `T.nilable(Integer)`, use `|| 0` to pass the typecheck
      rightpad = [actual_checksum_output, expected_checksum_output].map(&:size).max || 0

      # 7 spaces are added to align with `ofail` message, which adds `Error: ` at the beginning
      [actual_checksum_output.ljust(rightpad), (" " * 7) + expected_checksum_output.ljust(rightpad)]
    end

    sig { returns(Spinner) }
    def spinner
      @spinner ||= Spinner.new
    end

    sig { params(downloadable: Downloadable, future: Concurrent::Promises::Future, message: String, message_length_max: Integer).returns(String) }
    def message_with_progress(downloadable, future, message, message_length_max)
      tty_width = Tty.width
      return message unless tty_width.positive?

      available_width = tty_width - 3
      fetched_size = downloadable.fetched_size
      return message[0, available_width].to_s if fetched_size.blank?

      precision = 1
      size_length = 5
      unit_length = 2
      size_formatting_string = "%<size>#{size_length}.#{precision}f%<unit>#{unit_length}s"
      size, unit = Formatter.disk_usage_readable_size_unit(fetched_size, precision:)
      formatted_fetched_size = format(size_formatting_string, size:, unit:)

      total_size = downloadable.total_size
      formatted_total_size = if future.fulfilled?
        formatted_fetched_size
      elsif total_size
        size, unit = Formatter.disk_usage_readable_size_unit(total_size, precision:)
        format(size_formatting_string, size:, unit:)
      else
        # fill in the missing spaces for the size if we don't have it yet.
        "-" * (size_length + unit_length)
      end

      max_phase_length = 11
      phase = format("%-<phase>#{max_phase_length}s", phase: downloadable.phase.to_s.capitalize)
      progress = " #{phase} #{formatted_fetched_size}/#{formatted_total_size}"
      bar_length = [4, available_width - progress.length - message_length_max - 1].max
      if downloadable.phase == :downloading && total_size
        percent = (fetched_size.to_f / [1, total_size].max).clamp(0.0, 1.0)
        bar_used = (percent * bar_length).round
        bar_completed = "#" * bar_used
        bar_pending = " " * (bar_length - bar_used)
        progress = " #{bar_completed}#{bar_pending}#{progress}"
      end
      message_length = available_width - progress.length
      return message[0, available_width].to_s unless message_length.positive?

      padded_message = message[0, message_length].to_s.ljust(message_length)
      "#{padded_message}#{progress}"
    end

    # Animated spinner for download progress display.
    class Spinner
      FRAMES = [
        "⠋",
        "⠙",
        "⠚",
        "⠞",
        "⠖",
        "⠦",
        "⠴",
        "⠲",
        "⠳",
        "⠓",
      ].freeze

      sig { void }
      def initialize
        @start = T.let(Time.now, Time)
        @i = T.let(0, Integer)
      end

      sig { returns(String) }
      def to_s
        now = Time.now
        if @start + 0.1 < now
          @start = now
          @i = (@i + 1) % FRAMES.count
        end

        FRAMES.fetch(@i)
      end
    end

    at_exit do
      Homebrew::DownloadQueue.shutdown_default
    end
  end
end
