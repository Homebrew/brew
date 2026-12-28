# typed: true
# frozen_string_literal: true

require "test_bot"
require "utils/github/artifacts"

RSpec.describe Homebrew::TestBot::TestFormulae do
  subject(:test_formulae) do
    described_class.new(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)
  end

  describe "#cleanup_package_manager_caches" do
    it "removes caches that do not verify their contents but keeps content-addressed ones" do
      read_only = HOMEBREW_CACHE/"go_mod_cache/read-only"
      read_only.mkpath
      read_only.chmod(0555)
      (HOMEBREW_CACHE/"npm_cache").mkpath

      ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
      test_formulae.cleanup_package_manager_caches

      expect([HOMEBREW_CACHE/"go_mod_cache", HOMEBREW_CACHE/"npm_cache"]).to match([not_to_exist, exist])
    end
  end

  describe "#download_artifacts_from_previous_run!" do
    let!(:new_sha) do
      # Regression test: @downloaded_artifacts uses a hash with a default block, so we must use
      # [] (not .fetch) when accessing by SHA. Using .fetch(sha) would raise KeyError for new SHAs.
      "8e624f21ac73d02a609cfec1ce620ccfee3aa97c"
    end

    before do
      allow(GitHub).to receive(:pull_request_labels).with("owner", "repo", 1).and_return([])
      allow(GitHub::API).to receive_messages(credentials_type: :pat, open_graphql: { "repository" => {
        "object" => {
          "checkSuites" => {
            "nodes" => [
              {
                "status"      => "COMPLETED",
                "updatedAt"   => "2024-01-01T00:00:00Z",
                "workflowRun" => { "databaseId" => 1, "event" => "pull_request", "workflow" => { "name" => "CI" } },
                "checkRuns"   => { "nodes" => [{ "name" => "conclusion", "status" => "COMPLETED" }] },
              },
            ],
          },
        },
      } })
      allow(test_formulae).to receive_messages(
        previous_github_sha:  new_sha,
        github_event_payload: { "pull_request" => { "number" => 1 } },
        artifact_metadata:    [
          {
            "name"                 => "bottles",
            "archive_download_url" => "https://example.com/artifact",
            "id"                   => 1,
          },
        ],
      )
      allow(GitHub).to receive(:download_artifact)

      Dir.mktmpdir do |tmpdir|
        Dir.chdir(tmpdir) do
          with_env("GITHUB_REPOSITORY" => "owner/repo") do
            test_formulae.download_artifacts_from_previous_run!("bottles*", dry_run: false)
          end
        end
      end
    end

    it "does not raise KeyError when accessing downloaded_artifacts for a new SHA" do
      # Proves we passed the @downloaded_artifacts[sha] access for a new SHA without KeyError.
      expect(test_formulae.downloaded_artifacts[new_sha]).to include("bottles")
    end
  end

  describe "#previous_run_artifact_specifier", :needs_macos do
    it "matches artifacts from `xcode-` prefixed GitHub runners" do
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("27"))

      expect(File.fnmatch?("dependents{,_#{test_formulae.previous_run_artifact_specifier}*}",
                           "dependents_xcode-27", File::FNM_EXTGLOB)).to be(true)
    end
  end
end
