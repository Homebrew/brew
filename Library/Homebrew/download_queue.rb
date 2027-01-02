# typed: strict
# frozen_string_literal: true

require "downloadable"
require "retryable_download"
require "resource"
require "utils/output"

module Homebrew
  # Raised when a download is cancelled cooperatively.
  class CancelledDownloadError < StandardError; end

  # Manages a queue of concurrent downloads with cooperative cancellation support.
  class DownloadQueue
    include Utils::Output::Mixin

    sig { params(retries: Integer, force: T::Boolean, pour: T::Boolean, quiet: T::Boolean).void }
    def initialize(retries: 1, force: false, pour: false, quiet: false)
      require "concurrent/atomic/atomic_boolean"
      require "concurrent/atomic/event"
      require "concurrent/executor/fixed_thread_pool"
      require "concurrent/promises"
      require "concurrent/set"

      @concurrency = T.let(EnvConfig.download_concurrency, Integer)
      @failures_only = quiet
      quiet ||= @concurrency > 1
      @quiet = quiet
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

    at_exit do
      Homebrew::DownloadQueue.shutdown_default
    end
  end

  require_relative "download_queue/enqueue"
  require_relative "download_queue/fetch"
  require_relative "download_queue/output"
  require_relative "download_queue/failures"
  require_relative "download_queue/progress"
end
