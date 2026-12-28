# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-unversioned-casks"

RSpec.describe Homebrew::DevCmd::BumpUnversionedCasks do
  it_behaves_like "parseable arguments"

  it "skips an unsuitable Cask", :cask, :integration_test do
    caskfile = CoreCaskTap.instance.cask_dir/"versioned-test.rb"
    caskfile.write <<~RUBY
      cask "versioned-test" do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/versioned-test-1.0.zip"
      end
    RUBY
    CoreCaskTap.instance.clear_cache

    expect { brew "bump-unversioned-casks", "--dry-run", caskfile }
      .to output(/Unversioned Casks: 1.*Checking versioned-test/m).to_stdout
      .and output(/Skipping, not a single-app or PKG cask/).to_stderr
      .and be_a_success
  end

  context "with a cached download that has not changed" do
    sig { returns(Pathname) }
    let(:cached_state_file) { mktmpdir/"state.json" }

    before do
      write_test_file(CoreCaskTap.instance.new_cask_path("unversioned-test"), <<~RUBY)
        cask "unversioned-test" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/unversioned-test.zip"
        end
      RUBY
      CoreCaskTap.instance.clear_cache
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new)
        .and_return(instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true))
      allow(Cask::Download).to receive(:new)
        .and_return(instance_double(Cask::Download, time_file_size: [Time.utc(2026, 1, 2), 1024]))
      cached_state_file.write JSON.generate({
        "unversioned-test" => { "sha256" => "cached", "time" => "2026-01-02T00:00:00Z", "file_size" => 1024 },
      })
    end

    it "keeps the cached checksum", :aggregate_failures do
      expect { described_class.new(["--state-file=#{cached_state_file}", "unversioned-test"]).run }
        .to output(/Checking unversioned-test/).to_stdout
      expect(JSON.parse(cached_state_file.read).dig("unversioned-test", "sha256")).to eq("cached")
    end
  end
end
