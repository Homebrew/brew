# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::GenericUnar do
  sig { returns(UnpackStrategy::GenericUnar) }
  subject(:strategy) { described_class.new(path) }

  sig { returns(Pathname) }
  let(:path) { TEST_FIXTURE_DIR/"cask/container.rar" }

  it "is never detected from an extension or a file's contents", :aggregate_failures do
    expect(described_class.extensions).to be_empty
    expect(described_class.can_extract?(UnpackStrategy::Path.new(path))).to be false
  end

  describe "#dependencies" do
    it "needs the unar formula" do
      unar = formula("unar", url: "https://brew.sh/unar-1.0.tar.gz")
      allow(Formula).to receive(:[]).with("unar").and_return(unar)

      expect(strategy.dependencies).to eq([unar])
    end
  end

  describe "#extract" do
    it "extracts the archive with unar from its formula" do
      unpack_dir = mktmpdir
      expect(SystemCommand).to receive(:run)
        .with("unar", hash_including(
                        args: ["-force-overwrite", "-quiet", "-no-directory", "-output-directory", unpack_dir, "--",
                               path],
                        env:  { "PATH" => a_string_starting_with("#{HOMEBREW_PREFIX}/opt/unar/bin:") },
                      )).and_return(instance_double(SystemCommand::Result))

      strategy.extract(to: unpack_dir)
    end
  end
end
