# typed: strict
# frozen_string_literal: true

require "requirements/xcode_requirement"

RSpec.describe XcodeRequirement, :needs_macos do
  describe "#satisfied?" do
    it "is not satisfied without Xcode" do
      allow(MacOS::Xcode).to receive(:installed?).and_return(false)

      expect(described_class.new).not_to be_satisfied
    end

    it "is satisfied by any installed Xcode when no version is required" do
      allow(MacOS::Xcode).to receive(:installed?).and_return(true)

      expect(described_class.new).to be_satisfied
    end

    it "is only satisfied by an installed Xcode of at least the required version", :aggregate_failures do
      allow(MacOS::Xcode).to receive_messages(installed?: true, version: Version.new("15.0"))

      expect(described_class.new(["14.1"])).to be_satisfied
      expect(described_class.new(["16.0"])).not_to be_satisfied
    end
  end

  describe "#message" do
    it "says where to install an Xcode that this macOS can run" do
      allow(MacOS::Xcode).to receive(:latest_version).and_return("16.0")

      expect(described_class.new(["15.0"]).message).to eq(<<~EOS)
        A full installation of Xcode.app 15.0 is required to compile
        this software. Installing just the Command Line Tools is not sufficient.

        Xcode can be installed from the App Store.
      EOS
    end

    it "asks for a macOS upgrade when the required Xcode is too new for this macOS" do
      allow(MacOS::Xcode).to receive(:latest_version).and_return("14.0")
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("13"))

      expect(described_class.new(["15.0"]).message).to eq(<<~EOS)
        A full installation of Xcode.app 15.0 is required to compile
        this software. Installing just the Command Line Tools is not sufficient.

        Xcode 15.0 cannot be installed on macOS 13.
        You must upgrade your version of macOS.
      EOS
    end
  end

  describe "#inspect" do
    it "shows the required version and the remaining tags" do
      expect(described_class.new(["15.0", :build]).inspect).to eq('#<XcodeRequirement: version>="15.0" [:build]>')
    end
  end

  describe "#display_s" do
    it "includes the required version only when there is one", :aggregate_failures do
      expect(described_class.new.display_s).to eq("Xcode (on macOS)")
      expect(described_class.new(["15.0"]).display_s).to eq("Xcode >= 15.0 (on macOS)")
    end
  end
end
