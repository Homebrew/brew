# typed: true
# frozen_string_literal: true

require "retryable_download"

RSpec.describe Homebrew::RetryableDownload do
  subject(:download) { described_class.new(resource, tries: 3) }

  let(:resource) do
    Resource.new("foo").tap do |resource|
      resource.url("https://example.com/foo.tar.gz")
    end
  end

  it "prints download details to stderr when stdout is not a TTY" do
    allow(resource).to receive(:fetch).and_return(TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz")

    expect { download.fetch(verify_download_integrity: false) }
      .to output(include("Downloaded to:", "SHA-256:")).to_stderr
      .and not_to_output.to_stdout
  end

  it "prints retries to stderr when stdout is not a TTY" do
    allow(Utils).to receive(:sleep)
    allow(resource).to receive(:fetch).and_raise(DownloadError.new(resource, RuntimeError.new("network error")))

    expect { download.fetch }.to raise_error(DownloadError)
      .and output(/Retrying download/).to_stderr
      .and not_to_output.to_stdout
  end

  it "does not retry a local write failure", :aggregate_failures do
    allow(resource.downloader).to receive(:curl_headers).and_return({ responses: [] })
    expect(resource.downloader).to receive(:curl).once
                                                 .and_raise(ErrorDuringExecution.new(["curl"], status: 23))

    expect { download.fetch(quiet: true) }.to raise_error(DownloadWriteError)
  end
end
