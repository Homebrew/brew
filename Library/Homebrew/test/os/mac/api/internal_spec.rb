# typed: strict
# frozen_string_literal: true

require "api/internal"

RSpec.describe Homebrew::API::Internal do
  describe "::fetch_packages_api!" do
    it "raises when a released macOS version has no packages file" do
      stub_const("Homebrew::API::HOMEBREW_CACHE_API", mktmpdir)
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED))
      missing_file = ErrorDuringExecution.new(["curl"], status: 22, output: [[:stderr, "HTTP status: 404"]])
      allow(Homebrew::API).to receive(:fetch_json_api_file).and_raise(missing_file)

      expect { described_class.fetch_packages_api! }.to raise_error(ErrorDuringExecution, /HTTP status: 404/)
    end
  end
end
