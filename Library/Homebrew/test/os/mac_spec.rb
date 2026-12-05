# typed: true
# frozen_string_literal: true

require "bundle_version"
require "locale"
require "os/mac"

RSpec.describe OS::Mac do
  describe "::languages" do
    it "returns a list of all languages" do
      expect(described_class.languages).not_to be_empty
    end
  end

  describe "::language" do
    it "returns the first item from #languages" do
      expect(described_class.language).to eq(described_class.languages.first)
    end
  end

  describe "::sdk_path" do
    let(:clt_sdk_path) { Pathname("/tmp/clt/MacOS.sdk") }
    let(:clt_sdk) { OS::Mac::SDK.new(MacOSVersion.new("26"), clt_sdk_path, :clt) }
    let(:xcode_sdk_path) { Pathname("/tmp/xcode/MacOS.sdk") }
    let(:xcode_sdk) { OS::Mac::SDK.new(MacOSVersion.new("26"), xcode_sdk_path, :xcode) }

    before do
      allow_any_instance_of(OS::Mac::CLTSDKLocator).to receive(:sdk_if_applicable).and_return(clt_sdk)
      allow_any_instance_of(OS::Mac::XcodeSDKLocator).to receive(:sdk_if_applicable).and_return(xcode_sdk)
    end

    it "returns the Xcode SDK path on Xcode-only systems" do
      allow(OS::Mac::Xcode).to receive(:installed?).and_return(true)
      allow(OS::Mac::CLT).to receive(:installed?).and_return(false)
      expect(described_class.sdk_path).to eq(xcode_sdk_path)
    end

    it "returns the CLT SDK path on CLT-only systems" do
      allow(OS::Mac::Xcode).to receive(:installed?).and_return(false)
      allow(OS::Mac::CLT).to receive(:installed?).and_return(true)
      expect(described_class.sdk_path).to eq(clt_sdk_path)
    end
  end

  describe "::app_with_bundle_id" do
    let(:first_app) { mktmpdir/"First.app" }
    let(:second_app) { mktmpdir/"Second.app" }

    before do
      [first_app, second_app].each do |app|
        (app/"Contents").mkpath
        FileUtils.touch app/"Contents/Info.plist"
      end
      allow(described_class).to receive(:mdfind).and_return([first_app.to_s, second_app.to_s])
      allow(Homebrew::BundleVersion).to receive(:from_info_plist).and_return(nil)
    end

    it "prefers the newest app bundle" do
      stub_cask_bundle_version(first_app, short_version: "1.0", bundle_version: "1")
      stub_cask_bundle_version(second_app, short_version: "2.0", bundle_version: "2")

      expect(described_class.app_with_bundle_id("com.example.app")).to eq(second_app)
    end

    it "prefers an app bundle with a version to one without" do
      stub_cask_bundle_version(second_app, short_version: "1.0", bundle_version: "1")

      expect(described_class.app_with_bundle_id("com.example.app")).to eq(second_app)
    end

    it "returns the first app bundle when none has a version" do
      expect(described_class.app_with_bundle_id("com.example.app")).to eq(first_app)
    end
  end
end
