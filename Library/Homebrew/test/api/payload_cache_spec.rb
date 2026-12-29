# typed: strict
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API do
  describe "::cached_internal_packages_payload" do
    it "returns nil when the cached packages file disappears while it is read", :aggregate_failures do
      cache_dir = mktmpdir
      stub_const("Homebrew::API::HOMEBREW_CACHE_API", cache_dir)
      endpoint = "internal/packages.arm64_sequoia.jws.json"
      target = cache_dir/endpoint
      target.dirname.mkpath
      target.write("envelope")
      allow(File).to receive(:stat).and_call_original
      expect(File).to receive(:stat).with(target.to_s).and_raise(Errno::ENOENT)

      expect(described_class.cached_internal_packages_payload(endpoint, stale_seconds: nil)).to be_nil
    end
  end
end
