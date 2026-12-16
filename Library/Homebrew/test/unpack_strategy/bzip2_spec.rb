# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Bzip2 do
  subject(:path) { TEST_FIXTURE_DIR/"cask/container.bz2" }

  include_examples "UnpackStrategy::detect"
  include_examples "#extract", children: ["container"]

  context "with a bzip2 archive" do
    let!(:strategy) { described_class.new(path) }

    let(:dir) { mktmpdir.to_s }

    it "extracts with bzip2" do
      unpack_dir = Pathname(dir)
      target = unpack_dir/path.basename
      expect(strategy).to receive(:system_command!)
        .with("bzip2", args: ["-q", "-d", target], env: { "PATH" => an_instance_of(String) }, verbose: false)

      strategy.extract(to: unpack_dir)
    end
  end

  context "without resolving a formula" do
    let(:command_call) do
      receive(:system_command!).with(
        "bzip2",
        args:    ["-q", "-d", target],
        env:     Utils::Path.formula_opt_bin_env("bzip2", ORIGINAL_PATHS),
        verbose: false,
      )
    end

    let!(:strategy) { described_class.new(path) }

    let(:dir) { mktmpdir.to_s }

    let(:unpack_dir) { Pathname(dir) }

    let!(:target) { unpack_dir/path.basename }

    it "adds Homebrew bzip2 to PATH", :aggregate_failures do
      expect(Formula).not_to receive(:[])
      expect(strategy).to command_call

      strategy.extract(to: unpack_dir)
    end
  end
end
