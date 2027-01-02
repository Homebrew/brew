# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Lzip do
  subject(:path) { TEST_FIXTURE_DIR/"test.lz" }

  include_examples "UnpackStrategy::detect"

  describe "#dependencies" do
    it "needs the lzip formula" do
      lzip = formula("lzip", url: "https://brew.sh/lzip-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("lzip").and_return(lzip)

      expect(described_class.new(path).dependencies).to eq([lzip])
    end
  end

  describe "#extract" do
    it "decompresses a copy of the archive with lzip from its formula", :aggregate_failures do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("lzip", hash_including(
                        args: ["-d", "-q", unpack_dir/"test.lz"],
                        env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/lzip/bin:") },
                      )).and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)

      expect(unpack_dir/"test.lz").to exist
    end
  end
end
