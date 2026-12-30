# typed: strict
# frozen_string_literal: true

require "hardware"

RSpec.describe Hardware, :needs_macos do
  describe "::oldest_cpu" do
    it "is Westmere on Intel from macOS Ventura" do
      allow(Hardware::CPU).to receive(:arm64?).and_return(false)

      expect(described_class.oldest_cpu(MacOSVersion.new("13"))).to eq(:westmere)
    end
  end
end
