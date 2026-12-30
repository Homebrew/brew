# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Lha do
  subject(:path) { TEST_FIXTURE_DIR/"test.lha" }

  include_examples "UnpackStrategy::detect", deprecated: true

  describe "#dependencies" do
    it "needs the lha formula" do
      lha = formula("lha", url: "https://brew.sh/lha-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("lha").and_return(lha)

      expect(described_class.new(path).dependencies).to eq([lha])
    end
  end

  describe "#extract" do
    it "extracts the archive with lha from its formula" do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("lha", hash_including(
                       args: ["xq2w=#{unpack_dir}", path],
                       env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/lha/bin:") },
                     )).and_return(instance_double(SystemCommand::Result))

      described_class.new(path).extract(to: unpack_dir)
    end
  end
end
