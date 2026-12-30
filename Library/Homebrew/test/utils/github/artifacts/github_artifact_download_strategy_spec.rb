# typed: strict
# frozen_string_literal: true

require "utils/github/artifacts"

RSpec.describe GitHubArtifactDownloadStrategy do
  sig { returns(GitHubArtifactDownloadStrategy) }
  subject(:strategy) { described_class.new(url, "123", token: "github-token") }

  sig { returns(String) }
  def url = "https://api.github.com/repos/Homebrew/homebrew-core/actions/artifacts/123/zip"

  describe "#fetch" do
    it "downloads the artifact with the token and links its ID to the cached zip file", :aggregate_failures do
      allow(Utils::Curl).to receive(:curl_download).with(
        url,
        to:      strategy.temporary_path,
        header:  "Authorization: token github-token",
        secrets: ["github-token"],
        timeout: nil,
      ) do
        strategy.temporary_path.dirname.mkpath
        strategy.temporary_path.write("artifact")
      end

      expect { strategy.fetch }.to output("==> Downloading #{url}\n").to_stdout
      expect(strategy.cached_location.basename.to_s).to end_with("--artifact.zip")
      expect((HOMEBREW_CACHE/"gh-actions-artifact/artifact--123").read).to eq("artifact")
    end

    it "reuses a cached artifact", :aggregate_failures do
      strategy.cached_location.dirname.mkpath
      FileUtils.touch strategy.cached_location
      expect(Utils::Curl).not_to receive(:curl_download)

      expect { strategy.fetch }
        .to output("==> Downloading #{url}\nAlready downloaded: #{strategy.cached_location}\n").to_stdout
    end

    it "raises a download error when curl fails" do
      allow(Utils::Curl).to receive(:curl_download).and_raise(ErrorDuringExecution.new(["curl"], status: 22))

      expect { strategy.fetch }
        .to raise_error(CurlDownloadStrategyError, "Download failed: #{url}")
        .and output.to_stdout
    end
  end
end
