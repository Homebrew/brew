# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Download, :cask do
  describe "#download_name" do
    subject(:download_name) { described_class.new(cask).download_name }

    def token = "example-cask"
    let(:full_token) { token }
    let(:url) { instance_double(URL, to_s: url_to_s, specs: {}) }
    let(:url_to_s) { "https://example.com/app.dmg" }
    let(:version) { nil }
    let(:cask) { instance_double(Cask::Cask, token:, full_token:, version:, url:) }

    context "when cask has no version" do
      it "returns the cask token" do
        expect(download_name).to eq "example-cask"
      end
    end

    context "when the URL basename would create a short symlink name" do
      let(:version) { "1.0.0" }

      it "returns the cask token" do
        expect(download_name).to eq "example-cask"
      end
    end

    shared_context "when the URL basename would create a long symlink name" do
      let(:version) do
        "1.2.3,kch23dmbz6whmoogcbss45yi4c2kkq15gmemwys0hgwd3l7cahmx2ciagrlrgppatxaxarzazmdoerzmiisuf7mul4lgcays2dl3nl"
      end
      let(:url_to_s) do
        query = Array.new(50) { |i| "param#{i}=value#{i}" }.join("&")
        "https://example.com/app.dmg?#{query}"
      end
    end

    context "when the URL basename would create a long symlink name" do
      include_context "when the URL basename would create a long symlink name"

      it "returns the cask token" do
        expect(download_name).to eq "example-cask"
      end
    end

    context "when the URL basename would create a long symlink name and the cask is in a third-party tap" do
      include_context "when the URL basename would create a long symlink name"

      let(:full_token) { "third-party/tap/example-cask" }

      it "returns the cask token" do
        expect(download_name).to eq "example-cask"
      end
    end
  end

  describe "#eql?" do
    let(:downloads) do
      [nil, :no_check].map do |checksum|
        described_class.new(Cask::Cask.new("checksum") do
          url "https://brew.sh/example.zip"
          sha256 checksum if checksum
        end)
      end
    end

    it "distinguishes a missing checksum from `sha256 :no_check`" do
      expect(downloads.uniq.count).to eq(2)
    end

    it "never equals something that is not a cask download" do
      expect(downloads.first.eql?("https://brew.sh/example.zip")).to be(false)
    end
  end

  describe "#download_key" do
    it "does not look up the filename before downloading" do
      download = described_class.new(Cask::Cask.new("key") { url "https://example.com/app.zip" })
      expect(download.downloader).not_to receive(:curl_headers)
      download.download_key
    end
  end

  describe "#fetch" do
    it "applies --require-sha to a file downloaded for another cask" do
      download = described_class.new(Cask::CaskLoader.from_path(cask_path("no-checksum")), require_sha: true)

      expect { download.verify_download_integrity(TEST_FIXTURE_DIR/"cask/caffeine.zip") }
        .to raise_error(Cask::CaskError, /--require-sha/)
    end

    it "fails before downloading if sha256 :no_check is used with --require-sha", :aggregate_failures do
      no_checksum = Cask::CaskLoader.from_path(cask_path("no-checksum"))
      download = described_class.new(no_checksum, require_sha: true)

      expect(download).not_to receive(:downloader)
      expect { download.fetch }.to raise_error(/--require-sha/)
    end

    it "fails before downloading if sha256 is nil with --require-sha" do
      missing_checksum = Cask::CaskLoader.from_path(cask_path("missing-checksum"))
      download = described_class.new(missing_checksum, require_sha: true)
      allow(download).to receive(:downloader) { raise "download attempted" }

      expect { download.fetch }.to raise_error(Cask::CaskError, /--require-sha/)
    end

    it "fails before downloading if a platform checksum is missing" do
      Homebrew::SimulateSystem.with(os: :macos, arch: :intel) do
        cask = Cask::Cask.new("missing-platform-checksum") do
          version "1.2.3"
          sha256 arm: "0000000000000000000000000000000000000000000000000000000000000000"
          url "https://brew.sh/example.zip"
        end
        download = described_class.new(cask)
        allow(download).to receive(:downloader) { raise "download attempted" }

        expect { download.fetch }.to raise_error(Cask::CaskError, /`depends_on`/)
      end
    end

    it "reports a failed download as a cask error" do
      download = described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine")))
      allow(download.downloader).to receive(:fetch)
        .and_raise(CurlDownloadStrategyError.new("https://brew.sh/caffeine.zip", "curl: (6) Could not resolve host"))

      expect { download.fetch }.to raise_error(Cask::CaskError, <<~EOS.chomp)
        Download failed on Cask 'local-caffeine' with message: Download failed: https://brew.sh/caffeine.zip
        curl: (6) Could not resolve host
      EOS
    end
  end

  describe "#time_file_size" do
    it "asks a curl downloader for the remote modification time and size" do
      download = described_class.new(Cask::Cask.new("curl") { url "https://example.com/app.zip" })
      time_file_size = [Time.at(0), 1024]
      allow(download.downloader).to receive(:resolved_time_file_size).with(timeout: 5).and_return(time_file_size)

      expect(download.time_file_size(timeout: 5)).to eq(time_file_size)
    end

    it "is not supported for other download strategies" do
      download = described_class.new(Cask::Cask.new("git") { url "https://example.com/app.git" })

      expect { download.time_file_size }.to raise_error(ArgumentError, "not supported for this download strategy")
    end
  end

  describe "#staged_path_from_download_queue" do
    def download(tap: CoreCaskTap.instance, digest: "a" * 64, source: "app")
      described_class.new(Cask::Cask.new("example", tap:) do
        version "1.0"
        sha256 digest
        url "https://example.com/#{source}.zip"
      end)
    end

    let(:downloads) do
      [
        download,
        download(digest: "b" * 64),
        download(tap: Tap.fetch("user/repo")),
        download(digest: :no_check),
        download(digest: :no_check, source: "other"),
      ]
    end

    it "queues and stages different taps, checksums and unchecked URLs separately" do
      expect(downloads.uniq.map(&:staged_path_from_download_queue).uniq.size).to eq(downloads.size)
    end
  end

  describe "#stage_from_download_queue?" do
    it "does not mutate download state", :aggregate_failures do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      download = described_class.new(cask)

      expect(download).not_to receive(:primary_container)

      expect(download.stage_from_download_queue?(TEST_FIXTURE_DIR/"cask/caffeine.zip", pour: true)).to be(true)
      expect(cask.download).to be_nil
    end

    it "waits for the decompressor of a zstd-compressed tar archive" do
      cask = Cask::Cask.new("tool") do
        version "1"
        url "https://example.org/tool.tar.zst"
        container type: :tar
      end
      zstd = formula("zstd", url: "https://brew.sh/zstd-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("zstd").and_return(zstd)

      expect(described_class.new(cask).stage_from_download_queue?(TEST_FIXTURE_DIR/"cask/container.tar.zst",
                                                                  pour: true)).to be(false)
    end

    it "waits for a cask that the container needs for extraction to be installed", :aggregate_failures do
      download = described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine")))
      extractor = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))
      archive = TEST_FIXTURE_DIR/"cask/caffeine.zip"
      container = instance_double(UnpackStrategy::Zip, dependencies: [extractor])
      allow(UnpackStrategy).to receive(:detect).with(archive, type: nil, merge_xattrs: true).and_return(container)

      expect(download.stage_from_download_queue?(archive, pour: true)).to be(false)
      InstallHelper.stub_cask_installation(extractor, create_app_dirs: false)
      expect(download.stage_from_download_queue?(archive, pour: true)).to be(true)
    end
  end

  describe "#stage_from_download_queue", :needs_macos do
    let(:download) { described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine"))) }
    let(:unix_host) { 3 }
    let(:installer_zip) do
      archive = mktmpdir/"installer.zip"
      write_zip(archive, [["./", "", unix_host, 040711 << 16], ["__MACOSX/", "", unix_host, 040755 << 16],
                          ["Installer.pkg", "package", unix_host, 0100644 << 16],
                          ["settings.xml", "settings", unix_host, 0100644 << 16]])
      archive
    end

    it "stages a ZIP without moving the extracted installer individually" do
      allow(FileUtils).to receive(:mv).and_call_original
      allow(FileUtils).to receive(:mv).with(an_object_having_attributes(basename: Pathname("Installer.pkg")),
                                            anything, any_args).and_raise(Errno::EPERM)

      download.stage_from_download_queue(installer_zip, pour: true)

      staged = download.staged_path_from_download_queue
      expect([(staged/"Installer.pkg").read, (staged/"settings.xml").read]).to eq(%w[package settings])
    end

    it "unpacks a lone nested archive from a queued ZIP" do
      archive = mktmpdir/"nested.zip"
      write_zip(archive, [["container.tar.gz", (TEST_FIXTURE_DIR/"cask/container.tar.gz").binread, unix_host,
                           0100644 << 16]])

      download.stage_from_download_queue(archive, pour: true)

      expect(download.staged_path_from_download_queue.children(false)).to contain_exactly(Pathname("container"))
    end

    it "preserves the staging directory permissions when the ZIP specifies its root mode" do
      download.stage_from_download_queue(installer_zip, pour: true)

      expect(download.staged_path_from_download_queue.stat.mode & 0777).to eq(0777 & ~File.umask)
    end

    it "removes what it staged when staging fails", :aggregate_failures do
      staged_before_failure = []
      allow(Cask::Quarantine).to receive(:propagate) do |to:, **|
        staged_before_failure.concat(to.children(false))
        raise Cask::CaskQuarantinePropagationError.new(to, "")
      end

      expect { download.stage_from_download_queue(TEST_FIXTURE_DIR/"cask/caffeine.zip", pour: true) }
        .to raise_error(Cask::CaskQuarantinePropagationError)
      expect(staged_before_failure).to eq([Pathname("Caffeine.app")])
      expect(download.staged_path_from_download_queue).not_to exist
    end
  end

  describe "#purge_staged_from_download_queue" do
    it "removes stale markers with permission-aware removal", :aggregate_failures do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      download = described_class.new(cask)
      staged_marker = download.staged_path_from_download_queue_marker
      staged_marker.dirname.mkpath
      FileUtils.ln_s(download.staged_path_from_download_queue, staged_marker)

      expect(Cask::Utils).to receive(:gain_permissions_remove).with(staged_marker,
                                                                    command: SystemCommand).and_call_original

      download.purge_staged_from_download_queue

      expect(staged_marker).not_to exist
    end
  end

  describe "#downloaded_and_valid?" do
    let(:cached_download) { HOMEBREW_CACHE/"downloads/cask.zip" }

    let(:checksum) { Checksum.new(cached_download.sha256) }

    let(:cask) { instance_double(Cask::Cask, sha256: checksum) }

    let(:download) { described_class.new(cask) }

    before do
      cached_download.dirname.mkpath
      cached_download.write("already downloaded")

      allow(download).to receive(:cached_download).and_return(cached_download)
      allow(download).to receive(:verify_download_integrity) do |filename|
        filename.verify_checksum(checksum)
      end
    end

    it "quarantines valid cached downloads", :aggregate_failures do
      allow(Cask::Quarantine).to receive(:available?).and_return(true)

      expect(Cask::Quarantine).to receive(:cask!).with(cask:, download_path: cached_download)

      expect(download.downloaded_and_valid?).to be(true)
    end
  end

  describe "#verify_download_integrity" do
    subject(:verification) do
      cask = instance_double(Cask::Cask, token: "cask", sha256: expected_sha256, tap:,
                                         on_system_blocks_exist?: false, loaded_from_api?: false)
      described_class.new(cask).verify_download_integrity(downloaded_path)
    end

    let(:tap) { nil }
    let(:expected_sha256) { nil }
    let(:cafebabe) { "cafebabecafebabecafebabecafebabecafebabecafebabecafebabecafebabe" }
    let(:computed_sha256) { cafebabe }
    let(:downloaded_path) { Pathname.new("cask.zip") }

    before do
      allow(downloaded_path).to receive_messages(file?: true, sha256: computed_sha256)
    end

    context "when the expected checksum is :no_check" do
      let(:expected_sha256) { :no_check }

      it "warns about skipping the check" do
        expect { verification }.to output(/skipping verification/).to_stderr
      end
    end

    context "when the expected checksum is :no_check with an official tap" do
      let(:expected_sha256) { :no_check }

      let(:tap) { CoreCaskTap.instance }

      it "does not warn about skipping the check" do
        expect { verification }.not_to output(/skipping verification/).to_stderr
      end
    end

    context "when expected and computed checksums match" do
      let(:expected_sha256) { Checksum.new(cafebabe) }

      it "does not raise an error" do
        expect { verification }.not_to raise_error
      end
    end

    context "when the expected checksum is nil" do
      it "outputs an error" do
        expect { verification }.to output(/sha256 "#{computed_sha256}"/).to_stderr
      end
    end

    context "when the expected checksum is empty" do
      let(:expected_sha256) { Checksum.new("") }

      it "outputs an error" do
        expect { verification }.to output(/sha256 "#{computed_sha256}"/).to_stderr
      end
    end

    context "when expected and computed checksums do not match" do
      let(:expected_sha256) { Checksum.new("deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef") }

      it "raises an error" do
        expect { verification }.to raise_error ChecksumMismatchError
      end
    end
  end
end
