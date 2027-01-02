# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe BazaarDownloadStrategy do
  sig { returns(BazaarDownloadStrategy) }
  subject(:strategy) { described_class.new("bzr://https://example.com/repo", "foo", "1.0").tap(&:quiet!) }

  sig { returns(Pathname) }
  def cached_location = HOMEBREW_CACHE/"foo--bzr"

  sig { params(attributes: T.anything).returns(RSpec::Mocks::InstanceVerifyingDouble) }
  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  sig { params(stdout: String).void }
  def stub_log(stdout)
    allow(SystemCommand).to receive(:run)
      .with("bzr", hash_including(args: ["log", "-l", "1", "--timezone=utc", cached_location]))
      .and_return(command_result(stdout:))
  end

  describe "#source_modified_time" do
    it "returns the timestamp from a full log entry" do
      log_entry = <<~EOS
        ------------------------------------------------------------
        revno: 3
        committer: Joe Bloggs <joe@example.com>
        branch nick: trunk
        timestamp: Sat 2019-01-05 12:00:00 +0000
        message:
          Fix the thing
      EOS
      allow(SystemCommand).to receive(:run).and_return(instance_double(SystemCommand::Result, stdout: log_entry))

      expect(strategy.source_modified_time).to eq(Time.utc(2019, 1, 5, 12))
    end

    it "raises an error when the repository has no revisions" do
      stub_log("\n")

      expect { strategy.source_modified_time }.to raise_error(RuntimeError, "Could not get any timestamps from bzr!")
    end
  end

  describe "#fetch" do
    it "makes a lightweight checkout of a repository that is not cached" do
      expect(SystemCommand).to receive(:run)
        .with("bzr", hash_including(args: ["checkout", "--lightweight", "https://example.com/repo", cached_location]))
        .and_return(command_result)

      strategy.fetch
    end

    it "updates a cached checkout in place" do
      (cached_location/".bzr").mkpath

      expect(SystemCommand).to receive(:run)
        .with("bzr", hash_including(args: ["update"], chdir: cached_location))
        .and_return(command_result)

      strategy.fetch
    end
  end
end
