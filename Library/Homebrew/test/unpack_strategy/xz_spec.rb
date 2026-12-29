# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Xz do
  subject(:path) { TEST_FIXTURE_DIR/"cask/container.xz" }

  include_examples "UnpackStrategy::detect"

  describe "#dependencies" do
    it "needs the xz formula" do
      xz = formula("xz", url: "https://brew.sh/xz-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("xz").and_return(xz)

      expect(described_class.new(path).dependencies).to eq([xz])
    end
  end

  describe "#extract" do
    it "decompresses a copy of the archive with unxz from the xz formula", :aggregate_failures do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("unxz", hash_including(
                        args: ["-q", "-T0", "--", unpack_dir/"container.xz"],
                        env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/xz/bin:") },
                      )).and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)

      expect(unpack_dir/"container.xz").to exist
    end
  end
end
