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

    context "with a missing platform checksum" do
      let(:missing_checksum_cask) do
        Cask::Cask.new("missing-platform-checksum") do
          version "1.2.3"
          sha256 arm: "0000000000000000000000000000000000000000000000000000000000000000"
          url "https://brew.sh/example.zip"
        end
      end

      it "fails before downloading" do
        Homebrew::SimulateSystem.with(os: :macos, arch: :intel) do
          download = described_class.new(missing_checksum_cask)
          allow(download).to receive(:downloader) { raise "download attempted" }

          expect { download.fetch }.to raise_error(Cask::CaskError, /`depends_on`/)
        end
      end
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
  end

  describe "#stage_from_download_queue", :needs_macos do
    let(:download) { described_class.new(Cask::CaskLoader.from_path(cask_path("local-caffeine"))) }
    let(:installer_zip) do
      source = mktmpdir
      source.chmod(0711)
      (source/"__MACOSX").mkdir
      (source/"Installer.pkg").write("package")
      (source/"settings.xml").write("settings")
      archive = mktmpdir/"installer.zip"
      system "/usr/bin/tar", "--format", "zip", "--no-recursion", "-cf", archive.to_s, "-C", source.to_s,
             ".", "__MACOSX", "Installer.pkg", "settings.xml", exception: true
      archive
    end

    context "without moving the extracted installer individually" do
      before do
        allow(FileUtils).to receive(:mv).and_call_original
        allow(FileUtils).to receive(:mv).with(an_object_having_attributes(basename: Pathname("Installer.pkg")),
                                              anything, any_args).and_raise(Errno::EPERM)
      end

      it "stages a ZIP" do
        download.stage_from_download_queue(installer_zip, pour: true)

        staged = download.staged_path_from_download_queue
        expect([(staged/"Installer.pkg").read, (staged/"settings.xml").read]).to eq(%w[package settings])
      end
    end

    it "unpacks a lone nested archive from a queued ZIP" do
      archive = mktmpdir/"nested.zip"
      system "ditto", "-c", "-k", (TEST_FIXTURE_DIR/"cask/container.tar.gz").to_s, archive.to_s, exception: true

      download.stage_from_download_queue(archive, pour: true)

      expect(download.staged_path_from_download_queue.children(false)).to contain_exactly(Pathname("container"))
    end

    it "preserves the staging directory permissions when the ZIP specifies its root mode" do
      download.stage_from_download_queue(installer_zip, pour: true)

      expect(download.staged_path_from_download_queue.stat.mode & 0777).to eq(0777 & ~File.umask)
    end
  end

  describe "#purge_staged_from_download_queue" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:download) { described_class.new(cask) }

    let(:staged_marker) { download.staged_path_from_download_queue_marker }

    before do
      staged_marker.dirname.mkpath
      FileUtils.ln_s(download.staged_path_from_download_queue, staged_marker)
    end

    it "removes stale markers with permission-aware removal", :aggregate_failures do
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
