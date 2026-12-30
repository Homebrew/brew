# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe CVSDownloadStrategy do
  sig { params(url: String, cvs_module: T.nilable(String)).returns(CVSDownloadStrategy) }
  def strategy_with(url = "cvs://:ext:example.com:/cvsroot/foo", cvs_module: nil)
    specs = cvs_module ? { module: cvs_module } : {}
    described_class.new(url, "foo", "1.0", **specs).tap(&:quiet!)
  end

  sig { returns(Pathname) }
  def cached_location = HOMEBREW_CACHE/"foo--cvs"

  sig { returns(RSpec::Mocks::InstanceVerifyingDouble) }
  def command_result = instance_double(SystemCommand::Result)

  sig { params(args: String).returns(RSpec::Mocks::Matchers::Receive) }
  def cvs(*args) = receive(:run).with("cvs", hash_including(args:))

  describe "#fetch" do
    it "checks out a module named after the download when none is given" do
      expect(SystemCommand).to cvs("-Q", "-d", ":ext:example.com:/cvsroot/foo", "checkout", "-d", "foo--cvs", "foo")
        .and_return(command_result)

      strategy_with.fetch
    end

    it "checks out the module given in the specs" do
      expect(SystemCommand).to cvs("-Q", "-d", ":ext:example.com:/cvsroot/foo", "checkout", "-d", "foo--cvs", "bar")
        .and_return(command_result)

      strategy_with(cvs_module: "bar").fetch
    end

    it "logs in to a pserver before checking out the module at the end of the URL", :aggregate_failures do
      cvs_root = ":pserver:anonymous@example.com:/cvsroot/foo"
      strategy = strategy_with("cvs://#{cvs_root}:bar")

      expect(SystemCommand).to cvs("-Q", "-d", cvs_root, "login").ordered.and_return(command_result)
      expect(SystemCommand).to cvs("-Q", "-d", cvs_root, "checkout", "-d", "foo--cvs", "bar")
        .ordered
        .and_return(command_result)

      strategy.fetch

      expect(strategy.url).to eq(cvs_root)
    end

    it "updates a cached checkout in place" do
      (cached_location/"CVS").mkpath

      expect(SystemCommand).to receive(:run)
        .with("cvs", hash_including(args: ["-Q", "update"], chdir: cached_location))
        .and_return(command_result)

      strategy_with.fetch
    end
  end

  describe "#source_modified_time" do
    it "returns the newest modification time outside the directories CVS manages" do
      (cached_location/"src/CVS").mkpath
      FileUtils.touch cached_location/"src/old.c", mtime: Time.at(1_000)
      FileUtils.touch cached_location/"src/new.c", mtime: Time.at(2_000)
      FileUtils.touch cached_location/"src/CVS/Entries", mtime: Time.at(3_000)

      expect(strategy_with.source_modified_time).to eq(Time.at(2_000))
    end
  end

  describe "#last_commit" do
    it "returns the newest modification time as a timestamp" do
      cached_location.mkpath
      FileUtils.touch cached_location/"main.c", mtime: Time.at(2_000)

      expect(strategy_with.last_commit).to eq("2000")
    end
  end
end
