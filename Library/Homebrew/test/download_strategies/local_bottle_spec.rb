# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe LocalBottleDownloadStrategy do
  sig { returns(LocalBottleDownloadStrategy) }
  subject(:strategy) { described_class.new(bottle) }

  sig { returns(Pathname) }
  let(:bottle) { mktmpdir/"foo--1.0.arm64_sonoma.bottle.tar.gz" }

  it "uses the local bottle as its cached download" do
    expect(strategy.cached_location).to eq(bottle)
  end

  it "keeps the local bottle when clearing the cache" do
    FileUtils.touch bottle

    strategy.clear_cache

    expect(bottle).to exist
  end
end
