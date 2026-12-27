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
end
