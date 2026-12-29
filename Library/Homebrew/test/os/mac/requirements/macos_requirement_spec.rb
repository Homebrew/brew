# typed: strict
# frozen_string_literal: true

require "requirements/macos_requirement"

RSpec.describe MacOSRequirement, :needs_macos do
  describe "#message" do
    it "explains a maximum version for a formula" do
      requirement = described_class.new([:tahoe], comparator: "<=")

      expect(requirement.message).to eq <<~EOS
        This formula either does not compile or function as expected on macOS
        versions newer than Tahoe due to an upstream incompatibility.
      EOS
    end

    it "is empty for a maximum version of an unknown type" do
      requirement = described_class.new([:tahoe], comparator: "<=")

      expect(requirement.message(type: :bundle)).to eq("")
    end

    it "explains an exact version" do
      requirement = described_class.new([:tahoe], comparator: "==")

      expect(requirement.message).to eq("This formula does not run on macOS versions other than Tahoe.")
    end

    it "explains a list of exact versions" do
      requirement = described_class.new([[:sonoma, :sequoia, :tahoe]], comparator: "==")

      expect(requirement.message(type: :cask))
        .to eq("This cask does not run on macOS versions other than Sonoma, Sequoia and Tahoe.")
    end
  end
end
