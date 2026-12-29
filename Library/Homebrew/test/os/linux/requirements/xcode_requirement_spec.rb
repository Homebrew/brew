# typed: strict
# frozen_string_literal: true

require "requirements/xcode_requirement"

RSpec.describe XcodeRequirement do
  describe "#satisfied?" do
    it "never stops a build on Linux, whichever Xcode version is required" do
      expect(described_class.new(["99.0"])).to be_satisfied
    end
  end
end
