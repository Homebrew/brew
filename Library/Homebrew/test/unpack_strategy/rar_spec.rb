# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Rar do
  subject(:path) { TEST_FIXTURE_DIR/"cask/container.rar" }

  include_examples "UnpackStrategy::detect", deprecated: true

  describe "#dependencies" do
    it "needs the libarchive formula" do
      libarchive = formula("libarchive", url: "https://brew.sh/libarchive-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("libarchive").and_return(libarchive)

      expect(described_class.new(path).dependencies).to eq([libarchive])
    end
  end

  describe "#extract" do
    it "extracts the archive with bsdtar from the libarchive formula" do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("bsdtar", hash_including(
                          args: ["x", "-f", path, "-C", unpack_dir],
                          env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/libarchive/bin:") },
                        )).and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)
    end
  end
end
