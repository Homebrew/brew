# typed: true
# frozen_string_literal: true

require "download_strategy"

RSpec.describe GitHubGitDownloadStrategy do
  subject(:strategy) { described_class.new(url, name, version) }

  let(:name) { "brew" }
  let(:url) { "https://github.com/homebrew/brew.git" }
  let(:version) { nil }

  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  def set_remote_head
    receive(:run).with("git", hash_including(args: ["remote", "set-head", "origin", "--auto"]))
                 .and_return(command_result)
  end

  def read_remote_head(stdout)
    receive(:run)
      .with("git", hash_including(args:  ["symbolic-ref", "refs/remotes/origin/HEAD"],
                                  chdir: strategy.cached_location))
      .and_return(command_result(stdout:))
  end

  def stub_remote_head(stdout)
    allow(SystemCommand).to set_remote_head
    allow(SystemCommand).to read_remote_head(stdout)
  end

  it "parses the URL and sets the corresponding instance variables" do
    expect(strategy).to have_attributes(user: "homebrew", repo: "brew")
  end

  describe "#last_commit" do
    let(:version) { Version.new("HEAD") }

    it "returns the latest commit GitHub reports for the ref" do
      allow(GitHub).to receive(:last_commit).with("homebrew", "brew", "master", version, length: 7)
                                            .and_return("f68266e")

      expect(strategy.last_commit).to eq("f68266e")
    end
  end

  describe "#default_branch" do
    it "asks the remote for its HEAD branch only once", :aggregate_failures do
      expect(SystemCommand).to set_remote_head.once
      expect(SystemCommand).to read_remote_head("refs/remotes/origin/main\n").once

      expect(strategy.default_branch).to eq("main")
      expect(strategy.default_branch).to eq("main")
    end
  end

  describe "#default_refspec" do
    it "fetches only the remote's HEAD branch" do
      stub_remote_head("refs/remotes/origin/main\n")

      expect(strategy.default_refspec).to eq("+refs/heads/main:refs/remotes/origin/main")
    end

    it "fetches every branch when the remote's HEAD branch is unknown" do
      stub_remote_head("")

      expect(strategy.default_refspec).to eq("+refs/heads/*:refs/remotes/origin/*")
    end
  end

  describe "#commit_outdated?" do
    let(:version) { Version.new("HEAD") }
    let(:cached_location) { strategy.cached_location }

    context "when GitHub reports the latest commit" do
      before { allow(GitHub).to receive(:last_commit).and_return("f68266e0") }

      it "is outdated unless the latest commit is installed", :aggregate_failures do
        expect(strategy.commit_outdated?(nil)).to be true
        expect(strategy.commit_outdated?("0123456")).to be true
      end

      it "is outdated when the installed short commit is ambiguous" do
        allow(GitHub).to receive(:multiple_short_commits_exist?).with("homebrew", "brew", "f68266e").and_return(true)

        expect(strategy.commit_outdated?("f68266e")).to be true
      end

      it "is up to date and records the installed commit in the HEAD version", :aggregate_failures do
        allow(GitHub).to receive(:multiple_short_commits_exist?).and_return(false)

        expect(strategy.commit_outdated?("f68266e")).to be false
        expect(version.to_s).to eq("HEAD-f68266e")
      end
    end

    context "with a stale cached repository" do
      before do
        allow(GitHub).to receive_messages(last_commit: nil, multiple_short_commits_exist?: false)
        cached_location.mkpath
        cached_location.cd do
          system "git", "-c", "init.defaultBranch=master", "init"
          FileUtils.touch "README"
          system "git", "add", "--all"
          system "git", "commit", "-m", "stale commit"
        end
      end

      it "fetches the repository if the GitHub API is unavailable", :aggregate_failures do
        expect(strategy).to receive(:fetch_last_commit).and_return("f68266e")
        stale_commit = Utils.popen_read("git", "-C", cached_location, "rev-parse", "--short=7", "HEAD").chomp
        expect(strategy.commit_outdated?(stale_commit)).to be true
      end
    end

    it "fetches the repository for a HEAD version without a commit if the GitHub API is unavailable",
       :aggregate_failures do
      allow(GitHub).to receive(:last_commit).and_return(nil)
      expect(strategy).to receive(:fetch_last_commit).and_return("f68266e")

      expect(strategy.commit_outdated?(nil)).to be true
    end
  end
end
