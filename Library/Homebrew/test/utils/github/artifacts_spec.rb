# typed: strict
# frozen_string_literal: true

require "utils/github/artifacts"

RSpec.describe GitHub do
  describe "::download_artifact" do
    sig { returns(String) }
    def url = "https://api.github.com/repos/Homebrew/homebrew-core/actions/artifacts/123/zip"

    it "requires GitHub credentials" do
      allow(GitHub::API).to receive(:credentials).and_return(nil)

      expect { described_class.download_artifact(url, "123") }
        .to raise_error(GitHub::API::MissingAuthenticationError)
    end

    it "fetches the artifact with the user's credentials before unpacking it", :aggregate_failures do
      allow(GitHub::API).to receive(:credentials).and_return("github-token")
      downloader = instance_double(GitHubArtifactDownloadStrategy)
      allow(GitHubArtifactDownloadStrategy).to receive(:new)
        .with(url, "123", token: "github-token")
        .and_return(downloader)

      expect(downloader).to receive(:fetch).ordered
      expect(downloader).to receive(:stage).ordered

      described_class.download_artifact(url, "123")
    end
  end
end
