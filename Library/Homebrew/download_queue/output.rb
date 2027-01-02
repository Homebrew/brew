# typed: strict
# frozen_string_literal: true

module Homebrew
  class DownloadQueue
    sig { params(heading: String).void }
    def print_heading(heading)
      # Keep the heading on the same stream as the non-TTY report lines below.
      Utils::Output.progress_stream(tty:).puts oh1_title(heading, truncate: false)
      $stdout.flush if tty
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
      return 0 if @failures_only && !future.rejected?

      message = downloadable.download_queue_message
      if tty_with_cursor_move_support?
        message = message_with_progress(downloadable, future, message, message_length_max)
        stdout_print_and_flush "\r#{status} #{message}#{Tty.clear_to_end}#{newline}"
      elsif finished
        $stderr.puts "#{status} #{message}"
      end
      # A download can finish while its pending row is drawn. The next redraw reports it.
      return 1 if !finished || !future.rejected?

      handle_download_failure(downloadable, future, exception, allow_failures:)

      1
    end

    sig {
      params(downloadable: Downloadable, future: Concurrent::Promises::Future, exception: T.nilable(Exception),
             allow_failures: T::Boolean)
        .void
    }
    def handle_download_failure(downloadable, future, exception, allow_failures:)
      if allow_failures
        # Remove known-bad downloads so they cannot be reused, while
        # staying non-fatal for tolerated metadata prefetches.
        unlink_cached_download(downloadable) if exception.is_a?(ChecksumMismatchError)
      elsif exception.is_a?(ChecksumMismatchError)
        @failed_downloads << downloadable
        actual_message, expected_message =
          align_checksum_mismatch_message(downloadable.download_queue_message)

        report_or_defer_failure do
          ofail "#{actual_message} #{exception.expected}"
          puts "#{expected_message} #{exception.actual}"
        end
        # Remove the known-bad download so it can never be staged later.
        unlink_cached_download(downloadable)
      elsif exception && (exception.is_a?(CannotInstallFormulaError) ||
                          bottle_manifest_error?(downloadable, exception))
        # Fatal: unlike a missing blob (which then fails to stage), a
        # stale blob would still pour without the manifest tab that
        # drives relocation, so abort rather than stage a broken keg.
        unlink_cached_download(downloadable) if exception.is_a?(CannotInstallFormulaError)
        raise exception
      else
        failure_message = if exception.is_a?(DownloadError) && (cause = exception.cause).is_a?(ErrorDuringExecution)
          "#{cause.stderr.presence}#{cause.message}"
        else
          future.reason.to_s
        end
        @failed_downloads << downloadable
        report_or_defer_failure { ofail failure_message }
      end
    end

    sig { returns(T::Boolean) }
    def tty_with_cursor_move_support?
      tty && !@dumb_tty && !@failures_only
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
  end
end
