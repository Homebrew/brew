# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe BazaarDownloadStrategy do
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

      strategy = described_class.new("bzr://https://example.com/repo", "foo", "1.0")
      expect(strategy.source_modified_time).to eq(Time.utc(2019, 1, 5, 12))
    end
  end
end
