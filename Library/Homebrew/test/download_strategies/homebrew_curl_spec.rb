# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe HomebrewCurlDownloadStrategy do
  subject(:strategy) { described_class.new("https://example.com/foo.tar.gz", "foo", "1.2.3") }

  it "uses Homebrew's curl to resolve the filename" do
    allow(strategy).to receive(:curl_version).and_return(Version.new("8.15.0"))
    allow(Utils::Path).to receive(:formula_any_version_installed?).with("curl").and_return(true)
    expect(strategy).to receive(:curl_with_workarounds)
      .with(any_args, hash_including(use_homebrew_curl: true))
      .at_least(:once)
      .and_return(instance_double(SystemCommand::Result, success?: true, stdout: ""))

    strategy.basename
  end

  describe "#fetch" do
    before do
      allow(strategy).to receive_messages(curl_version: Version.new("8.15.0"),
                                          curl_headers: { responses: [{ headers: {} }] })
      strategy.quiet!
    end

    it "raises an error when Homebrew's curl is not installed" do
      allow(Utils::Path).to receive(:formula_any_version_installed?).with("curl").and_return(false)

      expect { strategy.fetch }.to raise_error(
        HomebrewCurlDownloadStrategyError,
        %r{Homebrew-installed `curl` is not installed for: https://example\.com/foo\.tar\.gz},
      )
    end

    it "downloads the file with Homebrew's curl", :aggregate_failures do
      allow(Utils::Path).to receive(:formula_any_version_installed?).with("curl").and_return(true)

      expect(strategy).to receive(:curl_with_workarounds)
        .with("--remote-time", "--output", strategy.temporary_path.to_s, any_args,
              hash_including(use_homebrew_curl: true)) do
        strategy.temporary_path.write("archive")
        instance_double(SystemCommand::Result, assert_success!: nil)
      end

      strategy.fetch

      expect(strategy.cached_location.read).to eq("archive")
    end
  end
end
