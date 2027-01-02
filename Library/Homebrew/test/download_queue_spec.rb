# typed: true
# frozen_string_literal: true

require "concurrent/atomic/atomic_fixnum"
require "concurrent/atomic/count_down_latch"
require "concurrent/promises"
require "download_queue"

RSpec.describe Homebrew::DownloadQueue do
  sig { returns(Homebrew::DownloadQueue) }
  subject(:download_queue) { described_class.new }

  def cached_download = HOMEBREW_CACHE/"downloads/testball--0.1.tar.gz"

  sig { returns(Downloadable) }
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
  sig { returns(Homebrew::RetryableDownload) }
  let(:retryable_download) { instance_double(Homebrew::RetryableDownload) }

  def checksum_mismatch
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

  context "with a TTY and multiple download failures" do
    let(:failure_message) { "line one\nline two" }

    let(:combined_output) do
      # Stub the write methods (rather than reassigning $stdout/$stderr) so both
      # streams append to one buffer in call order, the same way they'd interleave
      # on a real terminal.
      +""
    end

    before do
      stub_colour_terminal
      allow(downloadable).to receive(:fetched_size).and_return(nil)

      allow(retryable_download).to receive(:fetch)
        .and_raise(DownloadError.new(downloadable, RuntimeError.new(failure_message)))

      download_queue.enqueue(downloadable)

      allow($stdout).to receive(:print) { |message| combined_output << message }
      allow($stdout).to receive(:flush)
      allow($stderr).to receive(:puts) { |message| combined_output << "#{message}\n" }

      download_queue.fetch
    end

    it "defers multi-line failure details until the in-place redraw has finished", :aggregate_failures do
      show_cursor_index = combined_output.index(Tty.show_cursor)
      failure_index = combined_output.index(failure_message)

      expect([show_cursor_index, failure_index]).not_to include(nil)
      # The redraw loop assumes every line it prints in-place occupies exactly one
      # terminal row, so a multi-line failure must be held back until the cursor is
      # restored to normal scrolling, not printed while the redraw is still live.
      expect(failure_index).to be > show_cursor_index
    end
  end

  def bottle_manifest(downloaded:)
    manifest = instance_double(
      Resource::BottleManifest,
      cached_download:        HOMEBREW_CACHE/"downloads/testball_manifest.json",
      download_key:           HOMEBREW_CACHE/"downloads/testball_manifest.json",
      checksum:               nil,
      downloaded_and_valid?:  downloaded,
      downloader:             nil,
      download_queue_message: "Bottle Manifest testball",
      download_queue_name:    "testball",
      download_queue_type:    "Bottle Manifest",
    )
    allow(manifest).to receive(:is_a?) { |klass| klass == Resource::BottleManifest }
    manifest
  end

  context "with multiple download classes" do
    before do
      manifest = bottle_manifest(downloaded: true)
      download_queue.enqueue(manifest)
      download_queue.enqueue(downloadable)
    end

    it "fetches only the requested class and leaves the rest queued and unreported", :aggregate_failures do
      expect do
        download_queue.fetch(only: Resource::BottleManifest)
      end.to output(/Bottle Manifest testball/).to_stderr
      expect(download_queue.downloads.keys).to eq [downloadable]
    end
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

  it "does not report a download cancelled by an interrupt as a failure in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    allow(retryable_download).to receive(:fetch).and_raise(Interrupt)

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.not_to output.to_stderr
    expect(download_queue.failed_downloads).to be_empty
  end

  it "reports a failed download command by its own output and error", :aggregate_failures do
    command_error = ErrorDuringExecution.new(["curl", "https://brew.sh/testball-0.1.tar.gz"],
                                             status: 22, output: [[:stderr, "curl: (22) Not Found\n"]])
    allow(retryable_download).to receive(:fetch).and_raise(DownloadError.new(downloadable, command_error))

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.to output(
      /\A✘ Bottle testball\nError: curl: \(22\) Not Found\nFailure while executing; `curl \S+` exited with 22\./,
    ).to_stderr
    expect(download_queue.failed_downloads).to eq([downloadable])
  end

  context "with a corrupt cached download" do
    before do
      write_test_file(cached_download, "corrupt")
      allow(retryable_download).to receive(:fetch).and_raise(checksum_mismatch)
    end

    def expect_checksum_failure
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

    it "removes known-bad cached files for checksum mismatch failures", :aggregate_failures do
      expect_checksum_failure
    end

    it "removes known-bad cached files for checksum mismatch failures in serial mode", :aggregate_failures do
      allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
      expect_checksum_failure
    end
  end

  context "for tolerated checksum mismatches" do
    before do
      write_test_file(cached_download, "corrupt")
      allow(retryable_download).to receive(:fetch)
        .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

      download_queue.enqueue(downloadable)
    end

    it "removes known-bad cached files", :aggregate_failures do
      expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
      expect(cached_download).not_to exist
      expect(Homebrew).not_to have_failed
    end
  end

  context "for tolerated checksum mismatches in serial mode" do
    before do
      allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
      write_test_file(cached_download, "corrupt")
      allow(retryable_download).to receive(:fetch)
        .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

      download_queue.enqueue(downloadable)
    end

    it "removes known-bad cached files", :aggregate_failures do
      expect { download_queue.fetch(allow_failures: true) }.to output(/✘/).to_stderr
      expect(cached_download).not_to exist
      expect(Homebrew).not_to have_failed
    end
  end

  context "for fatal checksum mismatches" do
    before do
      write_test_file(cached_download, "corrupt")
      allow(retryable_download).to receive(:fetch)
        .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

      download_queue.enqueue(downloadable)
    end

    it "removes known-bad cached files", :aggregate_failures do
      expect { download_queue.fetch }.to output(/different checksum/).to_stderr
      expect(cached_download).not_to exist
      expect(download_queue.failed_downloads).to eq([downloadable])
    end
  end

  context "when downloads share a URL but not a checksum" do
    let(:resources) do
      [Digest::SHA256.hexdigest("archive"), "0" * 64].map do |sha256|
        Resource.new("testball").tap do |resource|
          resource.url "https://brew.sh/testball-0.1.tbz"
          resource.sha256 sha256
        end
      end
    end

    before do
      cache_prefix = resources.fetch(0).downloader.cache_prefix
      write_test_file(Pathname("#{cache_prefix}--testball-0.1.tbz"), "archive")
      resources.each { |resource| download_queue.enqueue(resource) }
      download_queue.fetch
    end

    it "only fails the download whose checksum does not match", :aggregate_failures do
      expect(download_queue.failed_downloads).to eq(resources.last(1))
      expect(resources.fetch(0).cached_download).to exist
    end

    it "reports the verification result of each download" do
      expect(resources.map { |resource| download_queue.downloaded_and_verified?(resource) }).to eq([true, false])
    end

    it "fails the download whose checksum does not match when it is queued again" do
      resources.values_at(0, 1, 1).each { |resource| download_queue.enqueue(resource) }
      download_queue.fetch

      expect(download_queue.failed_downloads).to eq(resources.last(1))
    end

    context "when they share a staged path" do
      before do
        staged_path = HOMEBREW_TEMP_CELLAR/"testball/0.1"
        resources.each do |resource|
          allow(resource).to receive(:staged_path_from_download_queue).and_return(staged_path)
        end
      end

      it "only fails the download whose checksum does not match" do
        resources.each { |resource| download_queue.enqueue(resource, stage: true) }
        download_queue.fetch

        expect(download_queue.failed_downloads).to eq(resources.last(1))
      end
    end
  end

  context "when a download is queued while the file it shares is being symlinked" do
    let(:user_agent) { :fake }
    let(:symlinking) { Concurrent::CountDownLatch.new }
    let(:queued) { Concurrent::CountDownLatch.new }

    def testball(sha256, user_agent:, name: "testball")
      Resource.new(name).tap do |resource|
        resource.url("https://brew.sh/testball-0.1.tbz", user_agent:)
        resource.sha256 sha256
      end
    end

    def symlinks_when_queued_twice(resource)
      symlinks = Concurrent::AtomicFixnum.new
      allow(resource.downloader).to receive(:create_symlink_to_cached_download).and_wrap_original do |create, path|
        symlinks.increment
        # Give the other thread time to find that there is no symlink yet.
        sleep 0.1
        create.call(path)
      end
      2.times { download_queue.enqueue(resource) }
      queued.count_down
      download_queue.fetch
      symlinks.value
    end

    before do
      resource = testball(Digest::SHA256.hexdigest("archive"), user_agent:)
      write_test_file(Pathname("#{resource.downloader.cache_prefix}--testball-0.1.tbz"), "archive")
      allow(resource.downloader).to receive(:create_symlink_to_cached_download) do
        symlinking.count_down
        queued.wait(5)
      end
      download_queue.enqueue(resource)
      raise "The shared file was not symlinked." unless symlinking.wait(5)
    end

    after { queued.count_down }

    it "queues a download with the same key" do
      expect { download_queue.enqueue(testball("0" * 64, user_agent: :fake)) }.not_to raise_error
    end

    it "symlinks the file once for a download with another name", :aggregate_failures do
      other = testball(Digest::SHA256.hexdigest("archive"), user_agent:, name: "other")
      expect(symlinks_when_queued_twice(other)).to eq(1)
      expect(other.downloader.symlink_location).to exist
    end

    context "when the downloads have different keys" do
      let(:user_agent) { nil }

      it "queues the download" do
        expect { download_queue.enqueue(testball("0" * 64, user_agent: :fake)) }.not_to raise_error
      end
    end
  end

  context "when downloads with different keys share a cached file" do
    let(:downloader) { CurlDownloadStrategy.new("https://brew.sh/testball-0.1.tbz", "testball", "0.1") }
    let(:other_downloadable) do
      instance_double(
        Downloadable,
        download_key:                    HOMEBREW_CACHE/"downloads/testball",
        checksum:                        nil,
        downloaded_and_valid?:           false,
        downloader:                      nil,
        download_queue_message:          "Resource testball",
        staged_path_from_download_queue: nil,
      )
    end

    before do
      allow(downloadable).to receive(:downloader).and_return(downloader)
      allow(retryable_download).to receive(:fetch).and_return(cached_download)
    end

    it "creates each symlink once" do
      symlink_targets = []
      allow(downloader).to receive(:create_symlink_to_cached_download) { |target| symlink_targets << target }
      [downloadable, other_downloadable].each { |download| download_queue.enqueue(download) }
      download_queue.fetch

      expect([symlink_targets, download_queue.failed_downloads]).to eq([[cached_download], []])
    end
  end

  context "when downloads share a cached file" do
    let(:shared_downloadable) do
      instance_double(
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
    end

    before do
      write_test_file(cached_download, "corrupt")
      shared_downloadable

      allow(retryable_download).to receive(:fetch)
        .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

      download_queue.enqueue(downloadable)
      download_queue.enqueue(shared_downloadable)
    end

    it "reports every fatal checksum mismatch", :aggregate_failures do
      expect { download_queue.fetch }.to output(/different checksum.*different checksum/m).to_stderr
      expect(cached_download).not_to exist
      expect(download_queue.failed_downloads).to contain_exactly(downloadable, shared_downloadable)
    end
  end

  context "when downloads finish while a pending row is drawn", timeout: 5 do
    def finish_while_drawing_first(*downloadables)
      release = Queue.new
      allow(retryable_download).to receive(:fetch) do
        release.pop
        yield
      end
      downloadables.each { |downloadable| download_queue.enqueue(downloadable) }

      message = downloadables.first.download_queue_message
      finish_downloads = lambda do
        release.close
        download_queue.downloads.each_value(&:wait)
        message
      end
      # `fetch` reads each message once to align the rows before it draws them.
      allow(downloadables.first).to receive(:download_queue_message)
        .and_invoke(-> { message }, finish_downloads, -> { message })
    end

    it "reports a failure once", :aggregate_failures do
      finish_while_drawing_first(downloadable) { raise checksum_mismatch }

      expect { download_queue.fetch }
        .to output(/\A✘ Bottle testball\nError: Bottle testball reports different checksum: .*\n\z/).to_stderr
      expect(download_queue.failed_downloads).to eq([downloadable])
    end

    it "reports a success once" do
      finish_while_drawing_first(bottle_manifest(downloaded: false), downloadable) { cached_download }

      expect { download_queue.fetch }
        .to output("✔︎ Bottle Manifest testball\n✔︎ Bottle testball\n").to_stderr
    end
  end

  context "for fatal checksum mismatches in serial mode" do
    before do
      allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
      write_test_file(cached_download, "corrupt")
      allow(retryable_download).to receive(:fetch)
        .and_raise(ChecksumMismatchError.new(cached_download, Checksum.new("aa" * 32), Checksum.new("bb" * 32)))

      download_queue.enqueue(downloadable)
    end

    it "removes known-bad cached files", :aggregate_failures do
      expect { download_queue.fetch }.to output(/different checksum/).to_stderr
      expect(cached_download).not_to exist
      expect(download_queue.failed_downloads).to eq([downloadable])
    end
  end

  it "cancels remaining downloads and raises on a bottle manifest failure in serial mode", :aggregate_failures do
    allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
    allow(retryable_download).to receive(:fetch).and_raise(Resource::BottleManifest::Error.new("manifest missing"))

    download_queue.enqueue(downloadable)

    expect(download_queue).to receive(:cancel)
    expect { download_queue.fetch }.to raise_error(Resource::BottleManifest::Error, /manifest missing/)
  end

  context "with a colour terminal" do
    before do
      stub_colour_terminal
      allow(downloadable).to receive(:fetched_size).and_return(nil)
      allow(retryable_download).to receive(:fetch).and_return(cached_download)

      # Build the queue while stdout is a TTY so it captures the TTY render path,
      # before the output matcher swaps $stdout to capture the redraw frames.
      download_queue.enqueue(downloadable)
    end

    let(:redraw) do
      include("\e[?2026h").and(
        satisfy("closes every synchronized update it opens") do |out|
          last_open = out.rindex("\e[?2026h")
          last_close = out.rindex("\e[?2026l")
          out.scan("\e[?2026h").length <= out.scan("\e[?2026l").length &&
            !last_open.nil? && !last_close.nil? && last_close > last_open
        end,
      )
    end

    it "brackets TTY redraw frames in a DEC 2026 synchronized update" do
      expect { download_queue.fetch }.to output(redraw).to_stdout
    end
  end

  it "does not clear below the frame while the terminal width is unchanged" do
    stub_colour_terminal
    allow(downloadable).to receive(:fetched_size).and_return(nil)
    allow(retryable_download).to receive(:fetch).and_return(cached_download)

    download_queue.enqueue(downloadable)

    expect { download_queue.fetch }.not_to output(include("\e[J")).to_stdout
  end

  context "when the terminal is resized while rendering progress" do
    before { Tty.size_stale! }
    after { Tty.size_stale! }

    describe "terminal width" do
      before do
        stub_colour_terminal
        allow($stdin).to receive(:tty?).and_return(true)
        allow($stdin).to receive(:winsize).and_return([24, 80], [24, 40])
        # Resize while rendering progress rather than in the download thread,
        # which starts as soon as the download is enqueued.
        allow(downloadable).to receive(:fetched_size) do
          Process.kill(:WINCH, Process.pid)
          nil
        end
        allow(retryable_download).to receive(:fetch).and_return(cached_download)
      end

      it "re-reads the terminal width" do
        allow(download_queue).to receive(:stdout_print_and_flush)

        download_queue.enqueue(downloadable)

        expect { download_queue.fetch }.to change(Tty, :width).from(80).to(40)
      end
    end

    describe "frame redraws" do
      before do
        stub_colour_terminal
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
      end

      it "clears below the frame on the next redraw" do
        expect { download_queue.fetch }.to output(include("\e[J")).to_stdout
      end
    end
  end

  context "when rendering progress" do
    let(:rendered_lines) { [] }

    before do
      stub_colour_terminal(width: 80)
      allow(downloadable).to receive_messages(fetched_size: 559_300_000, total_size: 559_300_000, phase: :downloading)
      allow(retryable_download).to receive(:fetch).and_return(cached_download)

      download_queue.enqueue(downloadable)

      allow(download_queue).to receive(:stdout_print_and_flush) do |message|
        rendered_lines << message if message.include?("559.3MB")
      end
      download_queue.fetch
    end

    it "leaves the final terminal column empty" do
      expect(Tty.strip_ansi(rendered_lines.fetch(0)).chomp.each_grapheme_cluster.count).to eq(Tty.width - 1)
    end
  end

  context "with a pending download of unknown total size", timeout: 5 do
    before do
      stub_colour_terminal(width: 80)
      progress_drawn = Queue.new
      allow(downloadable).to receive_messages(fetched_size: 512, total_size: nil)
      allow(downloadable).to receive(:phase) do
        progress_drawn << true
        :downloading
      end
      # Keep the download pending until its progress has been drawn.
      allow(retryable_download).to receive(:fetch) do
        progress_drawn.pop(timeout: 5)
        cached_download
      end

      download_queue.enqueue(downloadable)
    end

    it "fills in for the missing total size" do
      expect { download_queue.fetch }.to output(include("Downloading 512.0 B/-------")).to_stdout
    end
  end

  context "with characters echoed before a download progress row" do
    before do
      stub_colour_terminal(width: 80)
      allow(downloadable).to receive_messages(total_size: 1024, phase: :downloading)
      allow(downloadable).to receive(:fetched_size) do
        $stdout.print "ab"
        1024
      end
      download_queue.downloads[downloadable] = Concurrent::Promises.fulfilled_future(cached_download)
    end

    it "overwrites the echoed characters" do
      expect { download_queue.fetch }.to output(satisfy do |output|
        Tty.strip_ansi(Tty.collapse_carriage_returns(output)).start_with?("✔︎ Bottle testball")
      end).to_stdout
    end
  end

  context "with a pending row" do
    before do
      stub_colour_terminal(width: 80)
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
    end

    it "prevents echoed characters from wrapping before the cursor resets" do
      expect { download_queue.fetch }.to output(satisfy do |output|
        before_input, _, after_input = output.partition("ab")
        before_input.scan(/\e\[\?7[hl]/).last == "\e[?7l" && after_input.include?("\e[?7h")
      end).to_stdout
    end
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

  context "when quiet" do
    subject(:download_queue) { described_class.new(quiet: true) }

    before { allow($stdout).to receive(:tty?).and_return(false) }

    it "hides the heading and successful downloads" do
      allow(retryable_download).to receive(:fetch).and_return(cached_download)
      download_queue.enqueue(downloadable)

      expect { download_queue.fetch(heading: "Downloading Homebrew API data") }.not_to output.to_stderr
    end

    it "writes nothing to a terminal" do
      stub_colour_terminal
      allow(retryable_download).to receive(:fetch).and_return(cached_download)
      download_queue.enqueue(downloadable)

      expect { download_queue.fetch(heading: "Downloading Homebrew API data") }.not_to output.to_stdout
    end

    it "reports failed downloads" do
      download_queue.enqueue(downloadable)

      expect { download_queue.fetch }.to output(/✘ Bottle testball\n.*network blew up/m).to_stderr
    end

    it "hides the details of serial downloads" do
      allow(Homebrew::EnvConfig).to receive(:download_concurrency).and_return(1)
      expect(retryable_download).to receive(:fetch).with(quiet: true).and_return(cached_download)

      download_queue.enqueue(downloadable)
      download_queue.fetch
    end
  end

  context "when stdout is a TTY" do
    before do
      stub_colour_terminal
      allow(downloadable).to receive(:fetched_size).and_return(nil)
      allow(retryable_download).to receive(:fetch).and_return(cached_download)

      # Build the queue while stdout is a TTY so it captures the TTY render path,
      # before the output matcher swaps $stdout to capture the heading.
      download_queue.enqueue(downloadable)
    end

    it "prints the heading to stdout" do
      expect { download_queue.fetch(heading: "Downloading Homebrew API data") }
        .to output(/==>.*Downloading Homebrew API data/).to_stdout
    end
  end

  describe "download completion" do
    before do
      allow($stdout).to receive(:tty?).and_return(false)
      allow(retryable_download).to receive(:fetch) do
        sleep 0.1
        cached_download
      end
    end

    it "wakes without polling with sleep", :aggregate_failures do
      expect(download_queue).not_to receive(:sleep)

      expect do
        download_queue.enqueue(downloadable)
        download_queue.fetch
      end.to output(/✔︎ Bottle testball/).to_stderr
    end
  end

  context "with a valid checksum" do
    before do
      cached_download.dirname.mkpath
      cached_download.write("already downloaded")

      allow(downloadable).to receive(:downloaded_and_valid?).and_return(true)
    end

    it "skips fetching already downloaded files", :aggregate_failures do
      expect(retryable_download).not_to receive(:fetch)
      expect(downloadable).to receive(:downloader).and_return(nil)

      download_queue.enqueue(downloadable)
      download_queue.fetch
    end
  end

  def expect_staging(path)
    expect(downloadable).to receive(:stage_from_download_queue?).with(path, pour: false).and_return(true)
    expect(downloadable).to receive(:extracting!).ordered
    expect(downloadable).to receive(:stage_from_download_queue).with(path, pour: false).ordered
    expect(downloadable).to receive(:downloaded!).ordered
  end

  it "runs queued staging before completing the fetch", :aggregate_failures do
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    expect_staging(cached_download)
    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  def stub_colour_terminal(width: nil)
    allow(Tty).to receive(:width).and_return(width) if width
    allow($stdout).to receive(:tty?).and_return(true)
    ENV["TERM"] = "xterm-256color"
  end

  def stub_queued_staging
    allow(retryable_download).to receive(:fetch).and_return(cached_download)
    allow(downloadable).to receive_messages(stage_from_download_queue?: true, extracting!: nil)
  end

  it "reports a download whose queued staging failed verification as not verified" do
    stub_queued_staging
    allow(downloadable).to receive(:stage_from_download_queue).and_raise(checksum_mismatch)
    download_queue.enqueue(downloadable, stage: true)

    expect(download_queue.downloaded_and_verified?(downloadable)).to be(false)
  end

  it "uses the fetched path for queued staging when it changes during fetch", :aggregate_failures do
    fetched_download = HOMEBREW_CACHE/"downloads/fetched-testball--0.1.tar.gz"
    allow(retryable_download).to receive(:fetch).and_return(fetched_download)
    expect_staging(fetched_download)
    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  context "with a successful download" do
    let(:fetched_download) { HOMEBREW_CACHE/"downloads/fetched-testball--0.1.tar.gz" }

    it "reports its final location once" do
      future = Concurrent::Promises.fulfilled_future(fetched_download)
      download_queue.downloads[downloadable] = future
      download_queue.downloads[instance_double(Bottle, download_queue_message: "Bottle alias")] = future

      expect { download_queue.fetch(verbose: true) }.to output("==> Download locations\n#{fetched_download}\n")
        .to_stdout
    end
  end

  context "when interrupted during fetch setup", :aggregate_failures do
    before do
      download_queue.downloads[downloadable] = Concurrent::Promises.fulfilled_future(cached_download)
      allow(Context).to receive(:current).and_raise(Interrupt)
    end

    it "clears the queue and re-raises the interrupt" do
      expect { download_queue.fetch(verbose: true) }.to raise_error(Interrupt)
      expect(download_queue.downloads).to be_empty
    end

    it "keeps unfetched downloads queued when fetching only one class" do
      expect { download_queue.fetch(only: Resource::BottleManifest) }.to raise_error(Interrupt)
      expect(download_queue.downloads.keys).to eq([downloadable])
    end
  end

  def interrupt_fetch(started, **options)
    fetch_thread = Thread.current
    interrupter = Thread.new { fetch_thread.raise(Interrupt) if started.wait(1) }
    download_queue.fetch(**options)
  ensure
    interrupter.kill if interrupter && !interrupter.join(1)
  end

  context "when staging waits for the download queue" do
    let(:release) { Queue.new }
    let(:started) { Concurrent::CountDownLatch.new(2) }

    let(:staging_interrupted) { Queue.new }

    def wait_for_release
      started.count_down
      release.pop
    end

    before do
      stub_queued_staging
      allow(downloadable).to receive(:downloaded!)
      allow(downloadable).to receive(:download_queue_message) do
        wait_for_release
        "Bottle testball"
      end
      allow(downloadable).to receive(:stage_from_download_queue) do
        wait_for_release
      rescue Interrupt
        staging_interrupted << true
        raise
      end
      download_queue.enqueue(downloadable, stage: true)
    end

    it "interrupts queued staging when the fetch is interrupted", :aggregate_failures, timeout: 5 do
      expect { interrupt_fetch(started) }.to raise_error(Interrupt)
      expect(staging_interrupted.pop(timeout: 1)).to be(true)
    ensure
      release.close
    end
  end

  context "when shut down with a download in progress", :aggregate_failures, timeout: 5 do
    let(:download_started) { Queue.new }
    let(:download_interrupted) { Queue.new }
    let(:release_download) { Queue.new }

    before do
      allow(retryable_download).to receive(:fetch) do
        download_started << true
        release_download.pop
        cached_download
      rescue Interrupt
        download_interrupted << true
        raise
      end
    end

    after { release_download << true }

    it "cancels downloads that were never fetched" do
      download_queue.enqueue(downloadable)
      expect(download_started.pop(timeout: 1)).to be(true)
      # e.g. `Interrupt` reached the caller's `ensure` before `fetch` was called.
      download_queue.shutdown

      expect(download_interrupted.pop(timeout: 1)).to be(true)
    end

    it "cancels a download whose enqueue was interrupted" do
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
    end
  end

  context "when shut down after an interrupted fetch" do
    subject(:release_cleanup) { Queue.new }

    let(:started) { Concurrent::CountDownLatch.new(2) }

    let(:download_cleaned_up) { Queue.new }

    let(:shutdown_thread) { Thread.new { download_queue.shutdown } }

    before do
      # A bottle manifest whose download waits for the interrupt, so `fetch(only:)` has something to interrupt.
      manifest = bottle_manifest(downloaded: false)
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

      allow(retryable_download).to receive(:fetch) do
        started.count_down
        sleep
      rescue Interrupt
        # Like `SystemCommand` stopping curl before it raises again.
        release_cleanup.pop
        download_cleaned_up << true
        raise
      end

      download_queue.enqueue(manifest)
      download_queue.enqueue(downloadable)
    end

    after do
      release_cleanup << true
      shutdown_thread.join(1)
    end

    it "lets interrupted workers finish cleaning up", :aggregate_failures, timeout: 5 do
      # The bottle download is left queued, so `shutdown` still finds it unresolved.
      expect { interrupt_fetch(started, only: Resource::BottleManifest) }.to raise_error(Interrupt)

      # `shutdown` waits for the cleanup instead of interrupting the worker again.
      expect(shutdown_thread.join(0.5)).to be_nil
      release_cleanup << true
      shutdown_thread.join
      expect(download_cleaned_up.pop(timeout: 1)).to be(true)
    end
  end

  it "promotes an in-flight download to queued staging", :aggregate_failures do
    expect(retryable_download).to receive(:fetch).once.and_return(cached_download)
    expect_staging(cached_download)
    download_queue.enqueue(downloadable)
    download_queue.enqueue(downloadable, stage: true)
    download_queue.fetch
  end

  context "with the same destination once" do
    let(:bottles) do
      staged_path = HOMEBREW_TEMP_CELLAR/"testball/0.1"
      Array.new(2) do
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
    end

    before do
      bottles.each do |bottle|
        allow(bottle).to receive_messages(
          downloaded!:                nil,
          extracting!:                nil,
          stage_from_download_queue?: true,
        )
      end
    end

    it "stages duplicate downloads", :aggregate_failures do
      expect(retryable_download).to receive(:fetch).once.and_return(cached_download)
      expect(bottles.first).to receive(:stage_from_download_queue).once
      expect(bottles.second).not_to receive(:stage_from_download_queue)

      bottles.each { |bottle| download_queue.enqueue(bottle, stage: true) }
      download_queue.fetch
    end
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

      it "checks a bottle of a tap that does not attest when its index cannot be downloaded" do
        bottle = cached_bottle
        allow(Homebrew::Attestation).to receive(:attesting_tap?).and_return(false)
        expect(Utils::Attestation).to receive(:check_attestation).with(bottle, quiet: true)

        download_queue.enqueue(bottle, check_attestation: true)
        download_queue.fetch
      end

      it "fails a bottle of a tap that attests when its index cannot be downloaded", :aggregate_failures do
        bottle = cached_bottle
        allow(Homebrew::Attestation).to receive(:attesting_tap?).and_return(true)
        expect(Utils::Attestation).not_to receive(:check_attestation)

        download_queue.enqueue(bottle, check_attestation: true)
        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
      end
    end

    context "when the bottle's own manifest is not downloaded" do
      def platform_manifest = instance_double(Resource::BottleManifest, downloaded_and_valid?: false)

      # A bottle of a tap that attests, as a Homebrew/core one is.
      before { allow(Homebrew::Attestation).to receive(:attesting_tap?).and_return(true) }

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

      it "checks a bottle of a tap that does not attest without its own manifest when that cannot be downloaded" do
        bottle = cached_bottle
        allow(Homebrew::Attestation).to receive(:attesting_tap?).and_return(false)
        expect(Utils::Attestation).to receive(:check_attestation).with(bottle, quiet: true)

        download_queue.enqueue(bottle, check_attestation: true)
        download_queue.fetch
      end

      it "reports a manifest with the wrong checksum as the manifest's failure" do
        allow(retryable_download).to receive(:fetch).and_raise(checksum_mismatch)

        download_queue.enqueue(cached_bottle, check_attestation: true)
        expect { download_queue.fetch }.to raise_error(Resource::BottleManifest::Error, /SHA-256 mismatch/)
      end
    end

    # `retryable_download` fails every download, as a machine with no network does.
    shared_context "with the bottle and its manifests in the cache and no network" do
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
    end

    context "with the bottle and its manifests in the cache and no network" do
      include_context "with the bottle and its manifests in the cache and no network"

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

      it "does not verify a cached bottle whose bytes do not match its checksum", :aggregate_failures do
        bottle = cached_attested_bottle(from_api: true)
        allow(bottle).to receive(:downloaded_and_valid?).and_return(false)
        expect(Utils::Attestation).not_to receive(:check_attestation)

        download_queue.enqueue(bottle, check_attestation: true)

        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
      end
    end

    context "with a cached manifest that does not match its digest", :aggregate_failures do
      include_context "with the bottle and its manifests in the cache and no network"

      def enqueue_with_modified_manifest(bottle, resource)
        manifest = resource&.cached_download
        manifest&.write("modified")
        download_queue.enqueue(bottle, check_attestation: true)
        manifest
      end

      test_each_hash({ "manifest that the JSON API names"  => true,
                       "index that its bottle block names" => false }) do |cached, from_api|
        it "deletes the #{cached} and fails without another" do
          bottle = cached_attested_bottle(from_api:)
          manifest = enqueue_with_modified_manifest(bottle, bottle.github_packages_manifest_resource)
          expect { download_queue.fetch }.to raise_error(DownloadError, /network blew up/)
          expect(manifest&.exist?).to be(false)
        end
      end

      it "deletes a cached manifest that its index lists" do
        bottle = cached_attested_bottle(from_api: false)
        manifest = enqueue_with_modified_manifest(bottle, bottle.github_packages_platform_manifest_resource)
        expect { download_queue.fetch }.to output(/network blew up/).to_stderr
        expect(manifest&.exist?).to be(false)
      end
    end

    context "with a missing manifest and an unavailable registry", :aggregate_failures do
      include_context "with the bottle and its manifests in the cache and no network"

      let(:bottle) { cached_attested_bottle(from_api: true) }

      before { bottle.github_packages_manifest_resource&.clear_cache }

      # The registry failing is no reason to pour: each of these ends as a failed download.
      test_each_hash({
        "is down"             => "curl: (22) The requested URL returned error: 503",
        "times out"           => "curl: (28) Operation timed out after 5001 milliseconds",
        "limits request rate" => "curl: (22) The requested URL returned error: 429",
      }) do |outage, error|
        it "neither verifies nor stages a bottle when the registry #{outage} for its manifest" do
          allow(retryable_download).to receive(:fetch).and_raise(DownloadError.new(bottle, RuntimeError.new(error)))
          expect(Utils::Attestation).not_to receive(:check_attestation)
          expect(bottle).not_to receive(:stage_from_download_queue)
          download_queue.enqueue(bottle, check_attestation: true, stage: true)
          expect { download_queue.fetch }.to raise_error(DownloadError, /#{Regexp.escape(error)}/)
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
