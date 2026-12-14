# typed: true
# frozen_string_literal: true

require "concurrent/atomic/count_down_latch"
require "download_queue"

RSpec.describe Homebrew::DownloadQueue do
  subject(:download_queue) { described_class.new }

  let(:cached_download) { HOMEBREW_CACHE/"downloads/testball--0.1.tar.gz" }
  let(:downloadable) do
    instance_double(
      Downloadable,
      cached_download:,
      download_key: cached_download,
      checksum:                        nil,
      downloaded_and_valid?:           false,
      downloader:                      nil,
      download_queue_message:          "Bottle testball",
      download_queue_name:             "testball",
      download_queue_type:             "Bottle",
      staged_path_from_download_queue: nil,
    )
  end
  let(:multi_line_download_error) { DownloadError.new(downloadable, RuntimeError.new("line one\nline two")) }
  let(:retryable_download) { instance_double(Homebrew::RetryableDownload) }
  let(:checksum_mismatch) do
    ChecksumMismatchError.new(cached_download, Checksum.new("a" * 64), Checksum.new("b" * 64))
  end

  before do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(2)
    allow(retryable_download).to receive(:fetch).and_raise(DownloadError.new(downloadable,
                                                                             RuntimeError.new("network blew up")))
    allow(Homebrew::RetryableDownload).to receive(:new).and_return(retryable_download)
  end

  after do
    download_queue.shutdown
  end

  it "reports rejected download errors in parallel mode and marks the fetch as failed", :aggregate_failures do
    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to output(/network blew up/).to_stderr

    expect(download_queue.failed_downloads).to eq([downloadable])
    expect(Homebrew).to have_failed
  end

  it "reports whether a queued download failed without waiting for the whole queue" do
    download_queue.enqueue(downloadable)

    expect(download_queue.downloaded_and_verified?(downloadable)).to be(false)
  end

  it "remembers a verified download that `downloaded_and_valid?` can't vouch for after fetching" do
    # Like a bottle from a mirror rather than GitHub Packages.
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    download_queue.enqueue(downloadable)
    download_queue.fetch

    expect(download_queue.downloaded_and_verified?(downloadable)).to be(true)
  end

  it "defers multi-line failure details on a TTY until the in-place redraw has finished", :aggregate_failures do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(downloadable).to receive(:fetched_size).and_return(nil)
    allow(retryable_download).to receive(:fetch).and_raise(multi_line_download_error)

    download_queue.enqueue(downloadable)

    # Stub the write methods (rather than reassigning $stdout/$stderr) so both
    # streams append to one buffer in call order, the same way they'd interleave
    # on a real terminal.
    combined_output = +""
    allow($stdout).to receive(:print) { |message| combined_output << message }
    allow($stdout).to receive(:flush)
    allow($stderr).to receive(:puts) { |message| combined_output << "#{message}\n" }

    download_queue.fetch

    show_cursor_index = combined_output.index(Tty.show_cursor)
    failure_index = combined_output.index("line one\nline two")

    expect(show_cursor_index).not_to be_nil
    expect(failure_index).not_to be_nil
    # The redraw loop assumes every line it prints in-place occupies exactly one
    # terminal row, so a multi-line failure must be held back until the cursor is
    # restored to normal scrolling, not printed while the redraw is still live.
    expect(failure_index).to be > show_cursor_index
  end

  it "fetches only downloads of the given class and keeps others queued unreported", :aggregate_failures do
    manifest = instance_double(
      Resource::BottleManifest,
      cached_download:        HOMEBREW_CACHE/"downloads/testball_manifest.json",
      download_key:           HOMEBREW_CACHE/"downloads/testball_manifest.json",
      checksum:               nil,
      downloaded_and_valid?:  true,
      downloader:             nil,
      download_queue_message: "Bottle Manifest testball",
      download_queue_name:    "testball",
      download_queue_type:    "Bottle Manifest",
    )
    allow(manifest).to receive(:is_a?) { |klass| klass == Resource::BottleManifest }

    download_queue.enqueue(manifest)
    download_queue.enqueue(downloadable)

    expect do
      download_queue.fetch(only: Resource::BottleManifest)
    end.to output(/Bottle Manifest testball/).to_stderr
    expect(download_queue.downloads.keys).to eq [downloadable]
  end

  it "raises and clears queue state on a bottle manifest failure in parallel mode", :aggregate_failures do
    allow(retryable_download).to receive(:fetch).and_raise(Resource::BottleManifest::Error.new("manifest missing"))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to raise_error(Resource::BottleManifest::Error, /manifest missing/)
    expect(download_queue.downloads).to be_empty
  end

  it "reports but tolerates failed downloads when failures are allowed", :aggregate_failures do
    allow(retryable_download).to receive(:fetch).and_raise(Resource::BottleManifest::Error.new("manifest missing"))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
    expect(download_queue.failed_downloads).to be_empty
    expect(Homebrew).not_to have_failed
  end

  it "tolerates failed downloads in serial mode when failures are allowed", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    allow(retryable_download).to receive(:fetch).and_raise(Resource::BottleManifest::Error.new("manifest missing"))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
    expect(Homebrew).not_to have_failed
  end

  it "removes known-bad cached files for checksum mismatch failures", :aggregate_failures do
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    # The reported checksum comes from the failed verification rather than
    # rehashing the file, which the report itself has already removed.
    expect { download_queue.fetch }
      .to output(/Bottle testball reports different checksum: +#{"aa" * 32}/).to_stderr
      .and output(/checksum of downloaded file: +#{"bb" * 32}/).to_stdout
    expect(download_queue.failed_downloads).to eq([downloadable])
    expect(cached_download).not_to exist
    expect(Homebrew).to have_failed
  end

  it "removes known-bad cached files for checksum mismatch failures in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }
      .to output(/Bottle testball reports different checksum: +#{"aa" * 32}/).to_stderr
      .and output(/checksum of downloaded file: +#{"bb" * 32}/).to_stdout
    expect(download_queue.failed_downloads).to eq([downloadable])
    expect(cached_download).not_to exist
    expect(Homebrew).to have_failed
  end

  it "removes known-bad cached files for tolerated checksum mismatches", :aggregate_failures do
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
    expect(cached_download).not_to exist
    expect(Homebrew).not_to have_failed
  end

  it "removes known-bad cached files for tolerated checksum mismatches in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
    expect(cached_download).not_to exist
    expect(Homebrew).not_to have_failed
  end

  it "removes known-bad cached files for fatal checksum mismatches", :aggregate_failures do
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to output(/different checksum/).to_stderr
    expect(cached_download).not_to exist
    expect(download_queue.failed_downloads).to eq([downloadable])
  end

  it "reports every fatal checksum mismatch when downloads share a cached file", :aggregate_failures do
    write_test_file(cached_download, "corrupt")
    shared_downloadable = instance_double(
      Downloadable,
      cached_download:,
      download_key: cached_download,
      checksum:                        nil,
      downloaded_and_valid?:           false,
      downloader:                      nil,
      download_queue_message:          "API Source testball",
      download_queue_name:             "testball",
      download_queue_type:             "API Source",
      staged_path_from_download_queue: nil,
    )
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)
    download_queue.enqueue(shared_downloadable)

    expect { download_queue.fetch }.to output(/different checksum.*different checksum/m).to_stderr
    expect(cached_download).not_to exist
    expect(download_queue.failed_downloads).to contain_exactly(downloadable, shared_downloadable)
  end

  it "removes known-bad cached files for fatal checksum mismatches in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    write_test_file(cached_download, "corrupt")
    allow(retryable_download).to receive(:fetch)
      .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to output(/different checksum/).to_stderr
    expect(cached_download).not_to exist
    expect(download_queue.failed_downloads).to eq([downloadable])
  end

  it "cancels remaining downloads and raises on a bottle manifest failure in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    allow(retryable_download).to receive(:fetch).and_raise(Resource::BottleManifest::Error.new("manifest missing"))

    download_queue.enqueue(downloadable)

    expect(download_queue).to receive(:cancel)
    expect { download_queue.fetch }.to raise_error(Resource::BottleManifest::Error, /manifest missing/)
  end

  it "brackets TTY redraw frames in a DEC 2026 synchronized update" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(downloadable).to receive(:fetched_size).and_return(nil)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    # Build the queue while stdout is a TTY so it captures the TTY render path,
    # before the output matcher swaps $stdout to capture the redraw frames.
    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to output(
      include("\e[?2026h").and(
        satisfy("closes every synchronized update it opens") do |out|
          last_open = out.rindex("\e[?2026h")
          last_close = out.rindex("\e[?2026l")
          out.scan("\e[?2026h").length <= out.scan("\e[?2026l").length &&
            !last_open.nil? && !last_close.nil? && last_close > last_open
        end,
      ),
    ).to_stdout
  end

  it "does not clear below the frame while the terminal width is unchanged" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(downloadable).to receive(:fetched_size).and_return(nil)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.not_to output(include("\e[J")).to_stdout
  end

  context "when the terminal is resized while rendering progress" do
    before { Tty.size_stale! }
    after { Tty.size_stale! }

    it "re-reads the terminal width" do
      allow($stdout).to receive(:tty?).and_return(true)
      ENV["TERM"] = "xterm-256color"
      allow($stdin).to receive(:tty?).and_return(true)
      allow($stdin).to receive(:winsize).and_return([24, 80], [24, 40])
      # Resize while rendering progress rather than in the download thread,
      # which starts as soon as the download is enqueued.
      allow(downloadable).to receive(:fetched_size) do
        Process.kill(:WINCH, Process.pid)
        nil
      end
      allow(retryable_download).to receive(:fetch).and_return(cached_download)
      allow(download_queue).to receive(:stdout_print_and_flush)

      download_queue.enqueue(downloadable)

      expect { download_queue.fetch }.to change(Tty, :width).from(80).to(40)
    end

    it "clears below the frame on the next redraw" do
      allow($stdout).to receive(:tty?).and_return(true)
      ENV["TERM"] = "xterm-256color"
      allow($stdin).to receive(:tty?).and_return(true)
      allow($stdin).to receive(:winsize).and_return([24, 80], [24, 40])
      resized = Queue.new
      allow(downloadable).to receive(:fetched_size) do
        Process.kill(:WINCH, Process.pid)
        resized << true
        nil
      end
      # Keep the download pending until the resize so another frame is drawn.
      allow(retryable_download).to receive(:fetch) do
        resized.pop(timeout: 5)
        cached_download
      end

      download_queue.enqueue(downloadable)

      expect { download_queue.fetch }.to output(include("\e[J")).to_stdout
    end
  end

  it "leaves the final terminal column empty when rendering progress" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(Tty).to receive(:width).and_return(80)
    allow(downloadable).to receive_messages(fetched_size: 559_300_000, total_size: 559_300_000, phase: :downloading)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    download_queue.enqueue(downloadable)

    rendered_lines = []
    allow(download_queue).to receive(:stdout_print_and_flush) do |message|
      rendered_lines << message if message.include?("559.3MB")
    end
    download_queue.fetch

    expect(Tty.strip_ansi(rendered_lines.fetch(0)).chomp.each_grapheme_cluster.count).to eq(Tty.width - 1)
  end

  it "overwrites characters echoed before a download progress row" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(Tty).to receive(:width).and_return(80)
    allow(downloadable).to receive_messages(total_size: 1024, phase: :downloading)
    allow(downloadable).to receive(:fetched_size) do
      $stdout.print "ab"
      1024
    end
    download_queue.downloads[downloadable] = Concurrent::Promises.fulfilled_future(cached_download)

    expect { download_queue.fetch }.to output(satisfy do |output|
      Tty.strip_ansi(Tty.collapse_carriage_returns(output)).start_with?("✔︎ Bottle testball")
    end).to_stdout
  end

  it "keeps echoed characters from wrapping a pending row before the cursor resets" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(Tty).to receive(:width).and_return(80)
    allow(downloadable).to receive_messages(fetched_size: 512, total_size: 1024, phase: :downloading)
    future = Concurrent::Promises.resolvable_future
    download_queue.downloads[downloadable] = future

    allow(download_queue).to receive(:stdout_print_and_flush).and_wrap_original do |write, message|
      write.call(message)
      if message.include?("Bottle testball") && !future.resolved?
        $stdout.print "ab"
        future.fulfill(cached_download)
      end
    end

    expect { download_queue.fetch }.to output(satisfy do |output|
      before_input, _, after_input = output.partition("ab")
      before_input.scan(/\e\[\?7[hl]/).last == "\e[?7l" && after_input.include?("\e[?7h")
    end).to_stdout
  end

  it "emits no synchronized update sequences when stdout is not a TTY" do
    allow($stdout).to receive(:tty?).and_return(false)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.not_to output(/\e\[\?2026/).to_stdout
  end

  it "prints the heading to stderr when stdout is not a TTY" do
    allow($stdout).to receive(:tty?).and_return(false)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(heading: "Downloading Homebrew API data") }
      .to output(/^==> Downloading Homebrew API data$/).to_stderr
  end

  it "keeps the heading off stdout when stdout is not a TTY" do
    allow($stdout).to receive(:tty?).and_return(false)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(heading: "Downloading Homebrew API data") }
      .not_to output(/Downloading Homebrew API data/).to_stdout
  end

  it "prints the heading to stdout on a TTY" do
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
    allow(downloadable).to receive(:fetched_size).and_return(nil)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    # Build the queue while stdout is a TTY so it captures the TTY render path,
    # before the output matcher swaps $stdout to capture the heading.
    download_queue.enqueue(downloadable)

    expect { download_queue.fetch(heading: "Downloading Homebrew API data") }
      .to output(/==>.*Downloading Homebrew API data/).to_stdout
  end

  it "wakes when downloads complete instead of polling with sleep", :aggregate_failures do
    allow($stdout).to receive(:tty?).and_return(false)
    allow(retryable_download).to receive(:fetch) do
      sleep 0.1
      cached_download
    end

    expect(download_queue).not_to receive(:sleep)

    expect do
      download_queue.enqueue(downloadable)
      download_queue.fetch
    end.to output(/✔︎ Bottle testball/).to_stderr
  end

  it "skips fetching already downloaded files with a valid checksum", :aggregate_failures do
    cached_download.dirname.mkpath
    cached_download.write("already downloaded")

    allow(downloadable).to receive(:downloaded_and_valid?).and_return(true)

    expect(retryable_download).not_to receive(:fetch)
    expect(downloadable).to receive(:downloader).and_return(nil)

    download_queue.enqueue(downloadable)
    download_queue.fetch
  end

  it "runs queued staging before completing the fetch", :aggregate_failures do
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    expect(downloadable).to receive(:stage_from_download_queue?).with(cached_download, pour: false).and_return(true)
    expect(downloadable).to receive(:extracting!).ordered
    expect(downloadable).to receive(:stage_from_download_queue).with(cached_download, pour: false).ordered
    expect(downloadable).to receive(:downloaded!).ordered

    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  it "reports a download whose queued staging failed verification as not verified" do
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    allow(downloadable).to receive_messages(stage_from_download_queue?: true, extracting!: nil)
    allow(downloadable).to receive(:stage_from_download_queue).and_raise(checksum_mismatch)
    download_queue.enqueue(downloadable, stage: true)

    expect(download_queue.downloaded_and_verified?(downloadable)).to be(false)
  end

  it "uses the fetched path for queued staging when it changes during fetch", :aggregate_failures do
    fetched_download = HOMEBREW_CACHE/"downloads/fetched-testball--0.1.tar.gz"
    allow(retryable_download).to receive(:fetch).and_return(fetched_download)

    expect(downloadable).to receive(:stage_from_download_queue?).with(fetched_download, pour: false).and_return(true)
    expect(downloadable).to receive(:extracting!).ordered
    expect(downloadable).to receive(:stage_from_download_queue).with(fetched_download, pour: false).ordered
    expect(downloadable).to receive(:downloaded!).ordered

    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  it "reports the final location of a successful download once" do
    fetched_download = HOMEBREW_CACHE/"downloads/fetched-testball--0.1.tar.gz"
    future = Concurrent::Promises.fulfilled_future(fetched_download)
    download_queue.downloads[downloadable] = future
    download_queue.downloads[instance_double(Bottle, download_queue_message: "Bottle alias")] = future

    expect { download_queue.fetch(verbose: true) }.to output("==> Download locations\n#{fetched_download}\n")
      .to_stdout
  end

  it "interrupts queued staging when the fetch is interrupted", :aggregate_failures, timeout: 5 do
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    allow(downloadable).to receive_messages(stage_from_download_queue?: true, extracting!: nil, downloaded!: nil)
    started = Concurrent::CountDownLatch.new(2)
    staging_interrupted = Queue.new
    release = Queue.new
    allow(downloadable).to receive(:download_queue_message) do
      started.count_down
      release.pop
      "Bottle testball"
    end
    allow(downloadable).to receive(:stage_from_download_queue) do
      started.count_down
      release.pop
    rescue Interrupt
      staging_interrupted << true
      raise
    end

    download_queue.enqueue(downloadable, stage: true)
    fetch_thread = Thread.current
    interrupter = Thread.new { fetch_thread.raise(Interrupt) if started.wait(1) }

    expect { download_queue.fetch }.to raise_error(Interrupt)
    expect(staging_interrupted.pop(timeout: 1)).to be(true)
  ensure
    release&.close
    interrupter.kill if interrupter && !interrupter.join(1)
  end

  it "cancels downloads that were never fetched when shut down", :aggregate_failures, timeout: 5 do
    download_started = Queue.new
    download_interrupted = Queue.new
    release_download = Queue.new
    allow(retryable_download).to receive(:fetch) do
      download_started << true
      release_download.pop
      cached_download
    rescue Interrupt
      download_interrupted << true
      raise
    end

    download_queue.enqueue(downloadable)
    expect(download_started.pop(timeout: 1)).to be(true)
    # e.g. `Interrupt` reached the caller's `ensure` before `fetch` was called.
    download_queue.shutdown

    expect(download_interrupted.pop(timeout: 1)).to be(true)
  ensure
    release_download&.push(true)
  end

  it "cancels a download whose enqueue was interrupted when shut down", :aggregate_failures, timeout: 5 do
    download_started = Queue.new
    download_interrupted = Queue.new
    release_download = Queue.new
    allow(retryable_download).to receive(:fetch) do
      download_started << true
      release_download.pop
      cached_download
    rescue Interrupt
      download_interrupted << true
      raise
    end
    # e.g. `Interrupt` arrived right after the download was scheduled, before `enqueue` recorded it.
    allow(Concurrent::Promises).to receive(:future_on).and_wrap_original do |original, *args, &block|
      original.call(*args, &block)
      download_started.pop(timeout: 1)
      raise Interrupt
    end

    expect { download_queue.enqueue(downloadable) }.to raise_error(Interrupt)
    expect(download_queue.downloads).to be_empty
    download_queue.shutdown

    expect(download_interrupted.pop(timeout: 1)).to be(true)
  ensure
    release_download&.push(true)
  end

  context "when shut down after an interrupted fetch" do
    # A bottle manifest whose download waits for the interrupt, so `fetch(only:)` has something to interrupt.
    def blocked_manifest(started)
      manifest = instance_double(
        Resource::BottleManifest,
        cached_download:       HOMEBREW_CACHE/"downloads/testball_manifest.json",
        download_key:          HOMEBREW_CACHE/"downloads/testball_manifest.json",
        checksum:              nil,
        downloaded_and_valid?: false,
        downloader:            nil,
        download_queue_name:   "testball",
        download_queue_type:   "Bottle Manifest",
      )
      allow(manifest).to receive(:is_a?) { |klass| klass == Resource::BottleManifest }
      allow(manifest).to receive(:download_queue_message) do
        started.count_down
        # Wait here for the interrupt, so a TTY run never reaches the progress rendering.
        sleep
      end
      manifest_download = instance_double(Homebrew::RetryableDownload)
      allow(manifest_download).to receive(:fetch) { sleep }
      allow(Homebrew::RetryableDownload).to receive(:new) do |queued, **|
        queued.equal?(manifest) ? manifest_download : retryable_download
      end
      manifest
    end

    it "lets interrupted workers finish cleaning up", :aggregate_failures, timeout: 5 do
      started = Concurrent::CountDownLatch.new(2)
      release_cleanup = Queue.new
      download_cleaned_up = Queue.new
      allow(retryable_download).to receive(:fetch) do
        started.count_down
        sleep
      rescue Interrupt
        # Like `SystemCommand` stopping curl before it raises again.
        release_cleanup.pop
        download_cleaned_up << true
        raise
      end

      download_queue.enqueue(blocked_manifest(started))
      download_queue.enqueue(downloadable)
      fetch_thread = Thread.current
      interrupter = Thread.new { fetch_thread.raise(Interrupt) if started.wait(1) }

      # The bottle download is left queued, so `shutdown` still finds it unresolved.
      expect { download_queue.fetch(only: Resource::BottleManifest) }.to raise_error(Interrupt)

      shutdown_thread = Thread.new { download_queue.shutdown }
      # `shutdown` waits for the cleanup instead of interrupting the worker again.
      expect(shutdown_thread.join(0.5)).to be_nil
      release_cleanup << true
      shutdown_thread.join
      expect(download_cleaned_up.pop(timeout: 1)).to be(true)
    ensure
      release_cleanup&.push(true)
      interrupter.kill if interrupter && !interrupter.join(1)
      shutdown_thread&.join(1)
    end
  end

  it "promotes an in-flight download to queued staging", :aggregate_failures do
    expect(retryable_download).to receive(:fetch).once.and_return(cached_download)
    expect(downloadable).to receive(:stage_from_download_queue?).with(cached_download, pour: false).and_return(true)
    expect(downloadable).to receive(:extracting!).ordered
    expect(downloadable).to receive(:stage_from_download_queue).with(cached_download, pour: false).ordered
    expect(downloadable).to receive(:downloaded!).ordered

    download_queue.enqueue(downloadable)
    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  it "stages duplicate downloads with the same destination once", :aggregate_failures do
    staged_path = HOMEBREW_TEMP_CELLAR/"testball/0.1"
    bottles = Array.new(2) do
      instance_double(
        Bottle,
        cached_download:,
        download_key: cached_download,
        downloaded_and_valid?:           false,
        downloader:                      nil,
        download_queue_message:          "Bottle testball",
        download_queue_name:             "testball",
        download_queue_type:             "Bottle",
        staged_path_from_download_queue: staged_path,
      )
    end
    bottles.each do |bottle|
      allow(bottle).to receive_messages(
        downloaded!:                nil,
        extracting!:                nil,
        stage_from_download_queue?: true,
      )
    end
    expect(retryable_download).to receive(:fetch).once.and_return(cached_download)
    expect(bottles.first).to receive(:stage_from_download_queue).once
    expect(bottles.second).not_to receive(:stage_from_download_queue)

    bottles.each { |bottle| download_queue.enqueue(bottle, stage: true) }
    download_queue.fetch
  end

  context "when checking a bottle's attestation" do
    def index = nil
    def platform_manifest = nil

    def cached_bottle
      Bottle.allocate.tap do |bottle|
        allow(bottle).to receive_messages(
          cached_download:,
          download_key: cached_download,
          checksum:                                   nil,
          downloaded_and_valid?:                      true,
          downloader:                                 nil,
          download_queue_message:                     "Bottle testball",
          download_queue_name:                        "testball",
          download_queue_type:                        "Bottle",
          staged_path_from_download_queue:            nil,
          github_packages_manifest_resource:          index,
          github_packages_platform_manifest_resource: platform_manifest,
        )
      end
    end

    it "checks attestations for valid cached bottles" do
      bottle = cached_bottle
      expect(Utils::Attestation).to receive(:check_attestation).with(bottle, quiet: true)

      download_queue.enqueue(bottle, check_attestation: true)
      download_queue.fetch
    end

    it "does not stage a bottle whose attestation is rejected", :aggregate_failures do
      bottle = cached_bottle
      allow(Utils::Attestation).to receive(:check_attestation).and_raise(CannotInstallFormulaError, "rejected")

      expect(bottle).not_to receive(:stage_from_download_queue?)

      download_queue.enqueue(bottle, check_attestation: true, stage: true)
      expect { download_queue.fetch }.to raise_error(CannotInstallFormulaError, "rejected")
    end

    context "when the bottle's index is not downloaded" do
      def index_download = HOMEBREW_CACHE/"downloads/testball-0.1.bottle_manifest.json"

      def index
        instance_double(Resource::BottleManifest, downloaded_and_valid?: false, download_key: index_download,
                        cached_download: index_download, downloader: nil,
                        download_queue_message: "Bottle Manifest testball")
      end

      it "downloads the index before checking the attestation", :aggregate_failures do
        expect(retryable_download).to receive(:fetch).ordered.and_return(index_download)
        expect(Utils::Attestation).to receive(:check_attestation).ordered

        download_queue.enqueue(cached_bottle, check_attestation: true)
        download_queue.fetch
      end
    end

    context "when the bottle's own manifest is not downloaded" do
      def platform_manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)

      it "downloads it before checking the attestation", :aggregate_failures do
        expect(retryable_download).to receive(:fetch).ordered.and_return(cached_download)
        expect(Utils::Attestation).to receive(:check_attestation).ordered

        download_queue.enqueue(cached_bottle, check_attestation: true)
        download_queue.fetch
      end

      it "fails the bottle without checking the attestation when the manifest cannot be downloaded",
         :aggregate_failures do
        bottle = cached_bottle
        expect(Utils::Attestation).not_to receive(:check_attestation)

        download_queue.enqueue(bottle, check_attestation: true)
        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
        expect(download_queue.failed_downloads).to eq([bottle])
      end

      it "reports a manifest with the wrong checksum as the manifest's failure" do
        allow(retryable_download).to receive(:fetch).and_raise(checksum_mismatch)

        download_queue.enqueue(cached_bottle, check_attestation: true)
        expect { download_queue.fetch }.to raise_error(Resource::BottleManifest::Error, /SHA-256 mismatch/)
      end
    end

    # `retryable_download` fails every download, as a machine with no network does.
    context "with the bottle and its manifests in the cache and no network" do
      # The bottle that the real `publish-commit-bottles.yml` bundle attests.
      def bottle_sha256 = "6647e78fa0031ae48458496a4c46dee645fa8f8dda44d35f3a095627590e77b1"

      def manifest_annotations
        { "org.opencontainers.image.ref.name" => "6.3.0.arm64_linux.1", "sh.brew.bottle.digest" => bottle_sha256,
          "sh.brew.tab" => "{}" }
      end

      # A cached `gmp` bottle whose own manifest the JSON API names or, without
      # `from_api`, whose bottle block names the index that lists that manifest.
      def cached_attested_bottle(from_api:,
                                 attestation: (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read)
        manifest = JSON.generate("layers" => [], "annotations" => manifest_annotations.merge(
          { "sh.brew.attestation" => attestation }.compact,
        ))
        manifest_sha256 = Digest::SHA256.hexdigest(manifest)
        index = JSON.generate("manifests" => [{ "digest"      => "sha256:#{manifest_sha256}",
                                                "annotations" => manifest_annotations }])
        bottle_spec = BottleSpecification.new
        bottle_spec.rebuild(1)
        bottle_spec.manifest_sha256(Digest::SHA256.hexdigest(index)) unless from_api
        bottle_spec.sha256({ cellar: :any, arm64_linux: bottle_sha256,
                             manifest_sha256: (manifest_sha256 if from_api) }.compact)
        bottle = Bottle.new(formula("gmp") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/gmp-6.3.0.tar.gz"
        end, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_linux))
        # The real bottle is too large for a fixture and is not read to verify its attestation.
        allow(bottle).to receive(:downloaded_and_valid?).and_return(true)

        cached_index = bottle.github_packages_manifest_resource&.cached_download
        cached_index&.dirname&.mkpath
        if from_api
          cached_index&.write(manifest)
        else
          cached_index&.write(index)
          bottle.github_packages_platform_manifest_resource&.cached_download&.write(manifest)
        end
        bottle
      end

      test_each_hash({ "the JSON API names"                  => true,
                       "the index of its bottle block lists" => false }) do |named, from_api|
        it "verifies the bottle against the cached manifest that #{named}" do
          bottle = cached_attested_bottle(from_api:)

          download_queue.enqueue(bottle, check_attestation: true)
          download_queue.fetch

          expect(download_queue.downloaded_and_verified?(bottle)).to be(true)
        end
      end

      # What a manifest that matches its digest can still hold in place of the bottle's bundle.
      test_each_hash({
        "replayed from another bottle"  => [(TEST_FIXTURE_DIR/"attestation/dispatch-rebottle.json").read,
                                            /invalid build provenance/],
        "that is not a Sigstore bundle" => ["{}", /invalid build provenance/],
        "removed"                       => [nil, /no build provenance/],
      }) do |description, (attestation, rejection)|
        it "rejects the cached manifest that the JSON API names with its bundle #{description}" do
          allow(Homebrew::Attestation).to receive(:required?).and_return(true)
          download_queue.enqueue(cached_attested_bottle(from_api: true, attestation:), check_attestation: true)

          expect { download_queue.fetch }.to raise_error(CannotInstallFormulaError, rejection)
        end

        it "rejects the cached manifest that an index lists with its bundle #{description}" do
          allow(Homebrew::Attestation).to receive(:required?).and_return(true)
          download_queue.enqueue(cached_attested_bottle(from_api: false, attestation:), check_attestation: true)

          expect { download_queue.fetch }.to raise_error(CannotInstallFormulaError, rejection)
        end
      end

      test_each_hash({ "manifest that the JSON API names"  => true,
                       "index that its bottle block names" => false }) do |cached, from_api|
        it "deletes a cached #{cached} that does not match its digest and fails without another" do
          bottle = cached_attested_bottle(from_api:)
          cached_manifest = bottle.github_packages_manifest_resource&.cached_download
          cached_manifest&.write("modified")

          download_queue.enqueue(bottle, check_attestation: true)

          aggregate_failures do
            expect { download_queue.fetch }.to raise_error(DownloadError, /network blew up/)
            expect(cached_manifest&.exist?).to be(false)
          end
        end
      end

      it "deletes a cached manifest that its index lists and that does not match its digest", :aggregate_failures do
        bottle = cached_attested_bottle(from_api: false)
        cached_manifest = bottle.github_packages_platform_manifest_resource&.cached_download
        cached_manifest&.write("modified")

        download_queue.enqueue(bottle, check_attestation: true)

        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
        expect(cached_manifest&.exist?).to be(false)
      end

      it "does not verify a cached bottle whose bytes do not match its checksum", :aggregate_failures do
        bottle = cached_attested_bottle(from_api: true)
        allow(bottle).to receive(:downloaded_and_valid?).and_return(false)
        expect(Utils::Attestation).not_to receive(:check_attestation)

        download_queue.enqueue(bottle, check_attestation: true)

        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
      end

      # The registry failing is no reason to pour: each of these ends as a failed download.
      test_each_hash({
        "is down"             => "curl: (22) The requested URL returned error: 503",
        "times out"           => "curl: (28) Operation timed out after 5001 milliseconds",
        "limits request rate" => "curl: (22) The requested URL returned error: 429",
      }) do |outage, curl_error|
        it "neither verifies nor stages a bottle when the registry #{outage} for its manifest" do
          bottle = cached_attested_bottle(from_api: true)
          bottle.github_packages_manifest_resource&.clear_cache
          allow(retryable_download).to receive(:fetch).and_raise(DownloadError.new(bottle,
                                                                                   RuntimeError.new(curl_error)))

          aggregate_failures do
            expect(Utils::Attestation).not_to receive(:check_attestation)
            expect(bottle).not_to receive(:stage_from_download_queue)
            download_queue.enqueue(bottle, check_attestation: true, stage: true)
            expect { download_queue.fetch }.to raise_error(DownloadError, /#{Regexp.escape(curl_error)}/)
          end
        end
      end
    end
  end

  describe "Homebrew::DownloadQueue.default", order: :defined do
    it "memoizes the queue created on first use" do
      queue = instance_double(described_class, shutdown: nil)
      allow(described_class).to receive(:new).and_return(queue)

      expect(described_class.default).to be(queue)
    end

    it "does not leak a queue stubbed by an earlier example" do
      expect(described_class.default).to be_an_instance_of(described_class)
    end

    it "shuts down a memoized real queue when reset" do
      queue = described_class.default
      expect(queue).to receive(:shutdown)

      described_class.reset_default
    end
  end
end
