# typed: strict
# frozen_string_literal: true

require "unpack_strategy"

RSpec.describe UnpackStrategy::Air do
  sig { returns(UnpackStrategy::Air) }
  subject(:strategy) { described_class.new(path) }

  sig { returns(Pathname) }
  let(:path) { TEST_FIXTURE_DIR/"cask/container.air" }

  describe "#dependencies" do
    it "needs the adobe-air cask" do
      adobe_air = Cask::Cask.new("adobe-air")
      allow(Cask::CaskLoader).to receive(:load).with("adobe-air").and_return(adobe_air)

      expect(strategy.dependencies).to eq([adobe_air])
    end
  end

  describe "#extract" do
    it "installs the application silently with the Adobe AIR installer" do
      unpack_dir = mktmpdir
      installer = "/Applications/Utilities/Adobe AIR Application Installer.app/Contents/MacOS/" \
                  "Adobe AIR Application Installer"
      expect(SystemCommand).to receive(:run)
        .with(installer, hash_including(args: ["-silent", "-location", unpack_dir, path]))
        .and_return(instance_double(SystemCommand::Result))

      strategy.extract(to: unpack_dir)
    end
  end
end
