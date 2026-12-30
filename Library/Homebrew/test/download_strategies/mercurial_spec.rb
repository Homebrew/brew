# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe MercurialDownloadStrategy do
  sig { returns(MercurialDownloadStrategy) }
  subject(:strategy) { strategy_with }

  sig { params(tag: T.nilable(String), branch: T.nilable(String)).returns(MercurialDownloadStrategy) }
  def strategy_with(tag: nil, branch: nil)
    described_class.new("hg://https://example.com/repo", "foo", "1.0", tag:, branch:)
  end

  sig { returns(Pathname) }
  def cached_location = HOMEBREW_CACHE/"foo--hg"

  sig { params(attributes: T.anything).returns(RSpec::Mocks::InstanceVerifyingDouble) }
  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  sig { params(args: T.any(String, Pathname)).returns(RSpec::Mocks::Matchers::Receive) }
  def hg(*args) = receive(:run).with("hg", hash_including(args:))

  describe "#url" do
    it "omits the hg:// scheme" do
      expect(strategy.url).to eq("https://example.com/repo")
    end
  end

  describe "#source_modified_time" do
    it "returns the date of the tip changeset" do
      allow(SystemCommand).to hg("tip", "--template", "{date|isodate}", "-R", cached_location)
        .and_return(command_result(stdout: "2024-01-02 03:04 +0000"))

      expect(strategy.source_modified_time).to eq(Time.utc(2024, 1, 2, 3, 4))
    end
  end

  describe "#last_commit" do
    it "returns the short node of the working directory's parent" do
      allow(SystemCommand).to hg("parent", "--template", "{node|short}", "-R", cached_location)
        .and_return(command_result(stdout: "0123456789ab\n"))

      expect(strategy.last_commit).to eq("0123456789ab")
    end
  end

  describe "#source_revision" do
    it "returns the identifier of the checked out revision", :aggregate_failures do
      allow(SystemCommand).to hg("--cwd", cached_location, "identify", "--id")
        .and_return(command_result(stdout: "0123456789ab\n"), command_result(stdout: "\n"))

      expect(strategy.source_revision).to eq("0123456789ab")
      expect(strategy.source_revision).to be_nil
    end
  end

  describe "#fetch" do
    it "finds Mercurial in the mercurial formula's bin directory first" do
      opt_bin_path = "#{HOMEBREW_PREFIX}/opt/mercurial/bin:#{ENV.fetch("PATH")}"

      expect(SystemCommand).to receive(:run)
        .with("hg", hash_including(env: { "PATH" => opt_bin_path }))
        .and_return(command_result)

      strategy.quiet!
      strategy.fetch
    end

    context "with a cached repository" do
      before { (cached_location/".hg").mkpath }

      it "pulls and updates to the default branch", :aggregate_failures do
        expect(SystemCommand).to hg("--cwd", cached_location, "pull").ordered.and_return(command_result)
        expect(SystemCommand).to hg("--cwd", cached_location, "update", "--clean", "default")
          .ordered
          .and_return(command_result)

        expect { strategy.fetch }.to output(/Updating #{Regexp.escape(cached_location.to_s)}/).to_stdout
      end

      it "pulls and checks out only the given branch", :aggregate_failures do
        expect(SystemCommand).to hg("--cwd", cached_location, "pull", "--branch", "stable")
          .ordered
          .and_return(command_result)
        expect(SystemCommand).to hg("--cwd", cached_location, "update", "--clean", "stable")
          .ordered
          .and_return(command_result)

        expect { strategy_with(branch: "stable").fetch }.to output(/Checking out branch stable/).to_stdout
      end

      it "pulls and checks out only the given tag", :aggregate_failures do
        expect(SystemCommand).to hg("--cwd", cached_location, "pull", "--rev", "v1")
          .ordered
          .and_return(command_result)
        expect(SystemCommand).to hg("--cwd", cached_location, "update", "--clean", "v1")
          .ordered
          .and_return(command_result)

        expect { strategy_with(tag: "v1").fetch }.to output(/Checking out tag v1/).to_stdout
      end
    end
  end
end
