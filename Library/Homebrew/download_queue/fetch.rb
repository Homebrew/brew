# typed: strict
# frozen_string_literal: true

module Homebrew
  class DownloadQueue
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

      print_heading(heading) if heading && !@failures_only

      if concurrency == 1
        wait_for_downloads(fetchable_downloads, allow_failures:)
        return
      end

      report_parallel_downloads(fetchable_downloads, allow_failures:)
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

      locations = download_locations(fetchable_downloads, verbose:)

      if only.nil?
        downloads.clear
        @downloads_by_location.clear
        @staged_downloads_by_location.clear
        @symlink_targets.clear
      elsif fetchable_downloads
        # Keep unfetched downloads (and their location dedup entries) queued
        # for the next fetch.
        fetchable_downloads.each_key { |downloadable| downloads.delete(downloadable) }
        fetched_staging = fetchable_downloads.each_value.to_set
        @staged_downloads_by_location.delete_if { |_, future| fetched_staging.include?(future) }
      end

      ohai "Download locations", *locations if locations.present?
    end

    private

    sig {
      params(fetchable_downloads: T.nilable(T::Hash[Downloadable, Concurrent::Promises::Future]), verbose: T::Boolean)
        .returns(T.nilable(T::Array[Pathname]))
    }
    def download_locations(fetchable_downloads, verbose:)
      return if !verbose || !fetchable_downloads

      fetchable_downloads.each_value.filter_map { |future| future.value if future.fulfilled? }.uniq
    end

    sig { params(fetchable_downloads: T::Hash[Downloadable, Concurrent::Promises::Future], allow_failures: T::Boolean).void }
    def report_parallel_downloads(fetchable_downloads, allow_failures:)
      message_length_max = fetchable_downloads.each_key.map { it.download_queue_message.length }.max.to_i
      remaining_downloads = fetchable_downloads.to_a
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
            frame_width = clear_resized_frame(frame_width)

            finished_downloads, remaining_downloads = remaining_downloads.partition { |_, future| future.resolved? }

            finished_downloads.each do |downloadable, future|
              previous_pending_line_count -= 1
              output_message(downloadable, future, message_length_max, newline: "\n", finished: true, allow_failures:)
              stdout_print_and_flush_if_tty Tty.clear_to_end
            end

            previous_pending_line_count = print_pending_downloads(remaining_downloads, max_lines, message_length_max,
                                                                  allow_failures:)

            rewind_pending_lines(previous_pending_line_count)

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
    end

    sig { params(line_count: Integer).void }
    def rewind_pending_lines(line_count)
      if line_count == 1
        stdout_print_and_flush_if_tty Tty.move_cursor_beginning
      elsif line_count.positive?
        stdout_print_and_flush_if_tty Tty.move_cursor_up_beginning(line_count - 1)
      end
    end

    sig {
      params(remaining_downloads: T::Array[[Downloadable, Concurrent::Promises::Future]], max_lines: Integer,
             message_length_max: Integer, allow_failures: T::Boolean)
        .returns(Integer)
    }
    def print_pending_downloads(remaining_downloads, max_lines, message_length_max, allow_failures:)
      previous_pending_line_count = 0
      visible_downloads = [max_lines, remaining_downloads.size].min
      remaining_downloads.each_with_index do |(downloadable, future), i|
        break if previous_pending_line_count >= max_lines

        newline = "\n" if i < visible_downloads - 1
        previous_pending_line_count += output_message(downloadable, future, message_length_max,
                                                      newline:, finished: false, allow_failures:)
      end
      previous_pending_line_count
    end

    sig { params(frame_width: T.nilable(Integer)).returns(T.nilable(Integer)) }
    def clear_resized_frame(frame_width)
      # Terminals rewrap the frame already on screen when their width
      # changes, so clear any rows the next frame won't overwrite.
      if frame_width && (width = Tty.width) && width != frame_width
        frame_width = width
        stdout_print_and_flush Tty.clear_to_end_of_screen
      end
      frame_width
    end
  end
end
