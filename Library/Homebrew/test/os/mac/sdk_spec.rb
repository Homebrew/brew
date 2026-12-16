# typed: true
# frozen_string_literal: true

RSpec.describe OS::Mac::CLTSDKLocator do
  subject(:locator) { described_class.new }

  let(:big_sur_sdk) { OS::Mac::SDK.new(MacOSVersion.new("11"), "/some/path/MacOSX.sdk", :clt) }
  let(:monterey_sdk) { OS::Mac::SDK.new(MacOSVersion.new("12"), "/some/path/MacOSX12.sdk", :clt) }

  specify "#sdk_for", :aggregate_failures do
    allow(locator).to receive(:all_sdks).and_return([big_sur_sdk, monterey_sdk])

    expect(locator.sdk_for(MacOSVersion.new("11"))).to eq(big_sur_sdk)
    expect(locator.sdk_for(MacOSVersion.new("12"))).to eq(monterey_sdk)
    expect { locator.sdk_for(MacOSVersion.new("13")) }
      .to raise_error { |e| expect(e.class.name).to eq("OS::Mac::BaseSDKLocator::NoSDKError") }
  end

  describe "#sdk_if_applicable" do
    before do
      allow(locator).to receive(:all_sdks).and_return([big_sur_sdk])
    end

    it "returns the requested SDK" do
      expect(locator.sdk_if_applicable(MacOSVersion.new("11"))).to eq(big_sur_sdk)
    end

    it "returns the latest SDK if the requested version is not found" do
      expect(locator.sdk_if_applicable(MacOSVersion.new("12"))).to eq(big_sur_sdk)
    end

    it "returns the SDK matching the OS version if no version is specified" do
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("11"))
      expect(locator.sdk_if_applicable).to eq(big_sur_sdk)
    end

    it "returns the latest SDK on older OS versions when there's no matching SDK" do
      allow(locator).to receive(:all_sdks).and_return([monterey_sdk])
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("11"))
      expect(locator.sdk_if_applicable).to eq(monterey_sdk)
    end

    it "returns nil if the OS is newer than all SDKs" do
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("12"))
      expect(locator.sdk_if_applicable).to be_nil
    end
  end

  describe "#all_sdks" do
    let(:big_sur_sdk_prefix) { TEST_FIXTURE_DIR/"sdks/big_sur" }
    let(:malformed_sdk_prefix) { TEST_FIXTURE_DIR/"sdks/malformed" }

    context "with unversioned SDK directories" do
      let(:sdks) { locator.all_sdks }

      before { allow(locator).to receive(:sdk_prefix).and_return(big_sur_sdk_prefix.to_s) }

      it "reads the version from SDKSettings.json", :aggregate_failures do
        expect(sdks.count).to eq(1)

        sdk = sdks.first
        expect(sdk.path).to eq(big_sur_sdk_prefix/"MacOSX.sdk")
        expect(sdk.version).to eq(MacOSVersion.new("11"))
        expect(sdk.source).to eq(:clt)
      end
    end

    it "rejects malformed sdks" do
      allow(locator).to receive(:sdk_prefix).and_return(malformed_sdk_prefix.to_s)

      expect(locator.all_sdks).to be_empty
    end
  end
end
