# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::Pax do
  describe "#extract" do
    it "reads the archive with pax inside the unpack directory" do
      path = mktmpdir/"archive.pax"
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("pax", hash_including(args: ["-rf", path], chdir: unpack_dir))
        .and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)
    end
  end
end
