# typed: strict
# frozen_string_literal: true

require "api"
require "api/json_download"

RSpec.describe Homebrew::API::JSONDownload do
  sig { returns(Homebrew::API::JSONDownload) }
  subject(:download) { described_class.new("foo.json", target:, stale_seconds: 3600) }

  sig { returns(Pathname) }
  let(:target) { mktmpdir/"foo.json" }

  it "caches the download at the target" do
    expect(download.downloader.cached_location).to eq(target)
  end

  describe "#downloader" do
    it "has no fetched size before the target exists" do
      expect(download.downloader.fetched_size).to be_nil
    end

    it "fetches the endpoint into the target through the JSON API", :aggregate_failures do
      expect(Homebrew::API).to receive(:fetch_json_api_file).with("foo.json", target:, stale_seconds: 3600) do
        target.write("{}")
        [{}, true]
      end

      expect(download.downloader.fetch).to eq(target)
      expect(download.downloader.fetched_size).to eq(2)
    end
  end
end
