# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe NoUnzipCurlDownloadStrategy do
  sig { returns(NoUnzipCurlDownloadStrategy) }
  subject(:strategy) { described_class.new("https://example.com/caffeine.zip", "caffeine", "1.0") }

  describe "#stage" do
    it "copies the archive into the current directory without extracting it" do
      allow(strategy).to receive(:curl_headers).and_return({ responses: [{ headers: {} }] })
      archive = Pathname("#{strategy.cache_prefix}--caffeine.zip")
      archive.dirname.mkpath
      FileUtils.cp TEST_FIXTURE_DIR/"cask/caffeine.zip", archive
      staged = T.let([], T::Array[String])

      mktmpdir.cd { strategy.stage { staged.concat(Dir["*"]) } }

      expect(staged).to eq(["caffeine.zip"])
    end
  end
end
