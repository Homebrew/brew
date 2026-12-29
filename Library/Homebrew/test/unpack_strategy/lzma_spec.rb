# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::Lzma do
  sig { returns(UnpackStrategy::Lzma) }
  subject(:strategy) { described_class.new(TEST_FIXTURE_DIR/"cask/container.lzma") }

  describe "#dependencies" do
    it "needs the xz formula" do
      xz = formula("xz", url: "https://brew.sh/xz-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("xz").and_return(xz)

      expect(strategy.dependencies).to eq([xz])
    end
  end

  describe "#extract" do
    it "decompresses a copy of the archive with unlzma from the xz formula", :aggregate_failures do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("unlzma", hash_including(
                          args: ["-q", "--", unpack_dir/"container.lzma"],
                          env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/xz/bin:") },
                        )).and_return(instance_double(SystemCommand::Result))

      strategy.extract(to: unpack_dir)

      expect(unpack_dir/"container.lzma").to exist
    end
  end
end
