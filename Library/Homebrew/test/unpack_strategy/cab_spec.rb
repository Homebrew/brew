# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::Cab do
  sig { returns(UnpackStrategy::Cab) }
  subject(:strategy) { described_class.new(path) }

  sig { returns(Pathname) }
  let(:path) { TEST_FIXTURE_DIR/"cask/container.cab" }

  describe "#dependencies" do
    it "needs the cabextract formula" do
      cabextract = formula("cabextract", url: "https://brew.sh/cabextract-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("cabextract").and_return(cabextract)

      expect(strategy.dependencies).to eq([cabextract])
    end
  end

  describe "#extract" do
    it "extracts the archive with cabextract from its formula" do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("cabextract", hash_including(
                              args: ["-d", unpack_dir, "--", path],
                              env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/cabextract/bin:") },
                            )).and_return(instance_double(SystemCommand::Result))

      strategy.extract(to: unpack_dir)
    end
  end
end
