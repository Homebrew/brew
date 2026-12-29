# typed: strict
# frozen_string_literal: true

require "api/source_download"

RSpec.describe Homebrew::API::SourceDownload do
  sig { returns(Homebrew::API::SourceDownload) }
  subject(:download) { described_class.new(url, checksum, formula: nil) }

  sig { returns(String) }
  def url = "https://raw.githubusercontent.com/Homebrew/homebrew-core/abc123/Formula/f/foo.rb"

  sig { returns(Checksum) }
  def checksum = Checksum.new(Digest::SHA256.hexdigest("content"))

  before { allow(download.downloader).to receive(:curl_headers).and_return({ responses: [{ headers: {} }] }) }

  describe "::for_path" do
    it "rejects paths outside the repository" do
      expect do
        described_class.for_path(tap: "Homebrew/homebrew-core", git_head: "abc123", path: "../foo.rb", checksum:)
      end.to raise_error(ArgumentError, "API source path must be a relative path within the repository.")
    end
  end

  describe "#to_s" do
    it "names the cached download without the cache's downloads directory" do
      expect(download.to_s).to eq("#<Homebrew::API::SourceDownload: #{Digest::SHA256.hexdigest(url)}--foo.rb>")
    end
  end

  describe "#fetched_size" do
    it "is the size of what the downloader has fetched so far" do
      download.downloader.temporary_path.dirname.mkpath
      download.downloader.temporary_path.write("partial")

      expect(download.fetched_size).to eq(7)
    end
  end

  describe "#total_size" do
    it "asks the downloader for the total size only once", :aggregate_failures do
      expect(download.downloader).to receive(:total_size).once.and_return(1024)

      expect(download.total_size).to eq(1024)
      expect(download.total_size).to eq(1024)
    end
  end

  describe "#fetch" do
    it "wraps a failed download in an error that names the resource", :aggregate_failures do
      error = CurlDownloadStrategyError.new(url, "curl: (22) The requested URL returned error: 404")
      allow(download.downloader).to receive(:fetch).and_raise(error)

      expect { download.fetch }.to raise_error(DownloadError, <<~EOS) { |e| expect(e.cause).to eq(error) }
        Failed to download resource "foo.rb"
        Download failed: #{url}
        curl: (22) The requested URL returned error: 404
      EOS
    end
  end
end
