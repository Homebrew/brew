# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Zstd do
  let(:path) { TEST_FIXTURE_DIR/"cask/container.tar.zst" }

  it "is correctly detected" do
    # `UnpackStrategy.detect(path)` for a `.tar.XXX` file returns either `UnpackStrategy::Tar` if
    # the host's `tar` is able to extract that compressed file or `UnpackStrategy::XXX` otherwise,
    # such as `UnpackStrategy::Zstd`. On macOS `UnpackStrategy.detect("container.tar.zst")`
    # returns `UnpackStrategy::Zstd` and on Ubuntu 22.04 it returns `UnpackStrategy::Tar`,
    # because the host's version of `tar` is recent enough and `zstd` is installed.
    expect(UnpackStrategy.detect(path)).to(be_a(described_class).or(be_a(UnpackStrategy::Tar)))
  end

  describe "#dependencies" do
    it "needs the zstd formula" do
      zstd = formula("zstd", url: "https://brew.sh/zstd-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("zstd").and_return(zstd)

      expect(described_class.new(path).dependencies).to eq([zstd])
    end
  end

  describe "#extract" do
    it "decompresses a copy of the archive with unzstd from the zstd formula", :aggregate_failures do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("unzstd", hash_including(
                          args: ["-q", "-T0", "--rm", "--", unpack_dir/"container.tar.zst"],
                          env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/zstd/bin:") },
                        )).and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)

      expect(unpack_dir/"container.tar.zst").to exist
    end
  end
end
