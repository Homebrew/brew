# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::P7Zip do
  subject(:path) { TEST_FIXTURE_DIR/"cask/container.7z" }

  include_examples "UnpackStrategy::detect"

  describe "#dependencies" do
    it "needs the p7zip formula" do
      p7zip = formula("p7zip", url: "https://brew.sh/p7zip-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("p7zip").and_return(p7zip)

      expect(described_class.new(path).dependencies).to eq([p7zip])
    end
  end

  it "disables wildcard matching for archive names" do
    archive = mktmpdir/"archive?.7z"
    unpack_dir = mktmpdir
    strategy = described_class.new(archive)

    expect(strategy).to receive(:system_command!)
      .with("7zr", args: ["x", "-y", "-bd", "-bso0", "-spd", archive, "-o#{unpack_dir}"],
                   env: anything, verbose: false)

    strategy.extract(to: unpack_dir)
  end
end
