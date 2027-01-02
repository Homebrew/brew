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

    it "reads the SDKSettings.json version of unversioned SDKs folders", :aggregate_failures do
      allow(locator).to receive(:sdk_prefix).and_return(big_sur_sdk_prefix.to_s)

      sdks = locator.all_sdks
      expect(sdks.count).to eq(1)

      sdk = sdks.first
      expect(sdk.path).to eq(big_sur_sdk_prefix/"MacOSX.sdk")
      expect(sdk.version).to eq(MacOSVersion.new("11"))
      expect(sdk.source).to eq(:clt)
    end

    it "finds a versioned SDK in the Command Line Tools and ignores an unversioned one that matches it" do
      stub_const("OS::Mac::CLT::PKG_PATH", mktmpdir.to_s)
      sdks = Pathname(OS::Mac::CLT::PKG_PATH)/"SDKs"
      ["MacOSX.sdk", "MacOSX15.sdk"].each do |name|
        write_test_file(sdks/name/"SDKSettings.json", { "Version" => "15.2" }.to_json)
      end

      expect(locator.all_sdks.map(&:path)).to eq([sdks/"MacOSX15.sdk"])
    end

    it "rejects malformed sdks" do
      allow(locator).to receive(:sdk_prefix).and_return(malformed_sdk_prefix.to_s)

      expect(locator.all_sdks).to be_empty
    end
  end

  describe OS::Mac::XcodeSDKLocator do
    let(:xcode_prefix) { mktmpdir }

    sig { params(sdks: Pathname, version: String).returns(Pathname) }
    def write_sdk(sdks, version)
      sdk = sdks/"MacOSX.sdk"
      sdk.mkpath
      (sdk/"SDKSettings.json").write({ "Version" => version }.to_json)
      sdk
    end

    before { allow(OS::Mac::Xcode).to receive(:prefix).and_return(xcode_prefix) }

    describe "#all_sdks" do
      it "finds the SDKs inside the Xcode prefix" do
        sdk = write_sdk(xcode_prefix/"Platforms/MacOSX.platform/Developer/SDKs", "15.2")

        expect(locator.all_sdks)
          .to contain_exactly(have_attributes(version: MacOSVersion.new("15"), path: sdk, source: :xcode))
      end

      it "asks xcrun for the SDK platform when the Xcode prefix has no SDKs" do
        platform = mktmpdir
        sdk = write_sdk(platform/"Developer/SDKs", "15.2")
        xcrun = Pathname("/usr/bin/xcrun")
        allow(DevelopmentTools).to receive(:locate).with("xcrun").and_return(xcrun)
        allow(Utils).to receive(:popen_read).with(xcrun, "--show-sdk-platform-path").and_return("#{platform}\n")

        expect(locator.all_sdks).to contain_exactly(have_attributes(path: sdk, source: :xcode))
      end

      it "ignores an SDK with an unsupported version" do
        write_sdk(xcode_prefix/"Platforms/MacOSX.platform/Developer/SDKs", "9.0")

        expect(locator.all_sdks).to be_empty
      end
    end
  end
end
