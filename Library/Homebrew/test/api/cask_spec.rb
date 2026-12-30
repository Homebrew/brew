# typed: true
# frozen_string_literal: true

require "api"

RSpec.describe Homebrew::API::Cask do
  let(:cache_dir) { mktmpdir }

  before do
    stub_const("Homebrew::API::HOMEBREW_CACHE_API", cache_dir)
    described_class.clear_cache
  end

  def mock_curl_download(stdout:)
    allow(Utils::Curl).to receive(:curl_download) do |*_args, **kwargs|
      kwargs[:to].write stdout
    end
    allow(Homebrew::API).to receive(:verify_and_parse_jws) do |json_data|
      [true, json_data]
    end
  end

  describe "::source_download_cask" do
    it "refuses to download Ruby source without a checksum" do
      allow(Homebrew::API::Internal).to receive(:cask_struct).with("firefox") do
        Homebrew::API::CaskStruct.new(version: "1.0", ruby_source_path: "Casks/f/firefox.rb")
      end

      expect { described_class.source_download_cask("firefox") }
        .to raise_error(Cask::CaskUnavailableError, /checksum/)
    end
  end

  describe "::tap_migrations" do
    it "returns the cask tap migrations from the API" do
      mock_curl_download stdout: '{"old-cask": "homebrew/core"}'

      expect(described_class.tap_migrations).to eq({ "old-cask" => "homebrew/core" })
    end
  end

  describe "::all_casks" do
    let(:casks_json) do
      <<~EOS
        [{
          "token": "foo",
          "url": "https://brew.sh/foo"
        }, {
          "token": "bar",
          "url": "https://brew.sh/bar"
        }]
      EOS
    end
    let(:casks_hash) do
      {
        "foo" => { "url" => "https://brew.sh/foo" },
        "bar" => { "url" => "https://brew.sh/bar" },
      }
    end

    it "returns the expected cask JSON list" do
      mock_curl_download stdout: casks_json
      casks_output = described_class.all_casks
      expect(casks_output).to eq casks_hash
    end

    it "keeps the old tokens of a renamed cask" do
      mock_curl_download stdout: '[{"token": "foo", "old_tokens": ["old-foo"], "url": "https://brew.sh/foo"}]'

      expect(described_class.all_casks)
        .to eq("foo" => { "old_tokens" => ["old-foo"], "url" => "https://brew.sh/foo" })
    end
  end
end
