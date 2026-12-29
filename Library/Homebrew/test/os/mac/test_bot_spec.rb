# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot, :needs_macos do
  describe "::runner_os_title" do
    before { allow(MacOS).to receive(:version).and_return(MacOSVersion.new("15")) }

    it "names the macOS version and Apple Silicon" do
      allow(Hardware::CPU).to receive(:arm?).and_return(true)

      expect(described_class.runner_os_title).to eq("macOS Sequoia (15) on Apple Silicon")
    end

    it "names only the macOS version on Intel" do
      allow(Hardware::CPU).to receive(:arm?).and_return(false)

      expect(described_class.runner_os_title).to eq("macOS Sequoia (15)")
    end
  end
end
