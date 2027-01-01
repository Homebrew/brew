# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe OS::Mac::Diagnostic::Checks, :needs_macos do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  sig { params(prerelease: T::Boolean).void }
  def stub_macos_prerelease(prerelease)
    macos_version = MacOSVersion.new("15")
    allow(macos_version).to receive(:prerelease?).and_return(prerelease)
    allow(OS::Mac).to receive(:version).and_return(macos_version)
  end

  before { ENV.delete("GITHUB_ACTIONS") }

  describe "#check_xcode_up_to_date" do
    before do
      allow(MacOS::Xcode).to receive_messages(
        outdated?:              true,
        below_minimum_version?: false,
        version:                Version.new("15.0"),
        latest_version:         "16.0",
        update_instructions:    "Update Xcode from the App Store.",
      )
      stub_macos_prerelease(false)
    end

    it "reports an outdated Xcode as Tier 2" do
      expect(checks.check_xcode_up_to_date).to have_attributes(
        text:        "A newer Xcode release is available. You have Xcode 15.0.",
        tier:        2,
        remediation: have_attributes(text: <<~EOS),
          Update to Xcode 16.0 or delete the old version.
          Update Xcode from the App Store.
        EOS
      )
    end

    it "shows the current developer directory on a pre-release macOS" do
      stub_macos_prerelease(true)
      allow(Utils).to receive(:popen_read).with("/usr/bin/xcode-select", "-p")
                                          .and_return("/Library/Developer/CommandLineTools\n")

      expect(checks.check_xcode_up_to_date&.remediation&.text).to include(<<~EOS)
        If 16.0 is installed, you may need to:
          sudo xcode-select --switch /Applications/Xcode.app
        Current developer directory is:
          /Library/Developer/CommandLineTools
      EOS
    end

    it "leaves an Xcode below the minimum version to the minimum version check" do
      allow(MacOS::Xcode).to receive(:below_minimum_version?).and_return(true)

      expect(checks.check_xcode_up_to_date).to be_nil
    end

    it "is silent on GitHub Actions" do
      ENV["GITHUB_ACTIONS"] = "true"

      expect(checks.check_xcode_up_to_date).to be_nil
    end
  end

  describe "#check_clt_up_to_date" do
    before do
      allow(MacOS::CLT).to receive_messages(
        outdated?:              true,
        below_minimum_version?: false,
        update_instructions:    "Update them from Software Update.",
      )
    end

    it "reports outdated Command Line Tools as Tier 2" do
      expect(checks.check_clt_up_to_date).to have_attributes(
        text:        "A newer Command Line Tools release is available.",
        tier:        2,
        remediation: have_attributes(text: "Update them from Software Update."),
      )
    end

    it "leaves Command Line Tools below the minimum version to the minimum version check" do
      allow(MacOS::CLT).to receive(:below_minimum_version?).and_return(true)

      expect(checks.check_clt_up_to_date).to be_nil
    end

    it "is silent on GitHub Actions" do
      ENV["GITHUB_ACTIONS"] = "true"

      expect(checks.check_clt_up_to_date).to be_nil
    end
  end

  describe "#check_xcode_minimum_version" do
    it "reports an Xcode below the minimum version with its non-default prefix" do
      allow(MacOS::Xcode).to receive_messages(
        below_minimum_version?: true,
        version:                Version.new("12.0"),
        default_prefix?:        false,
        prefix:                 Pathname("/Applications/Xcode-12.app/Contents/Developer"),
        bundle_path:            Pathname("/Applications/Xcode-12.app"),
        latest_version:         "16.0",
        update_instructions:    "Update Xcode from the App Store.",
      )

      expect(checks.check_xcode_minimum_version).to have_attributes(
        text:        <<~EOS,
          Xcode 12.0 => /Applications/Xcode-12.app/Contents/Developer at /Applications/Xcode-12.app is below the minimum supported version.
        EOS
        remediation: have_attributes(text: <<~EOS),
          Update to Xcode 16.0 or delete the old version.
          Update Xcode from the App Store.
        EOS
      )
    end
  end

  describe "#check_clt_minimum_version" do
    it "reports Command Line Tools below the minimum version" do
      allow(MacOS::CLT).to receive_messages(
        below_minimum_version?: true,
        update_instructions:    "Update them from Software Update.",
      )

      expect(checks.check_clt_minimum_version).to have_attributes(
        text:        "Your Command Line Tools are below the minimum supported version.\n",
        remediation: have_attributes(text: "Update them from Software Update."),
      )
    end
  end

  describe "#check_xcode_prefix" do
    it "reports an Xcode prefix containing a space" do
      allow(MacOS::Xcode).to receive(:prefix).and_return(Pathname("/Applications/Xcode 16.app/Contents/Developer"))

      expect(checks.check_xcode_prefix&.text)
        .to start_with("Xcode is installed to a directory with a space in the name.")
    end
  end

  describe "#check_xcode_prefix_exists" do
    it "reports an Xcode prefix that does not exist" do
      prefix = mktmpdir/"Xcode.app/Contents/Developer"
      allow(MacOS::Xcode).to receive(:prefix).and_return(prefix)

      expect(checks.check_xcode_prefix_exists&.text).to eq <<~EOS
        The directory Xcode is reportedly installed to doesn't exist:
          #{prefix}
      EOS
    end
  end

  describe "#check_xcode_select_path" do
    sig { returns(Pathname) }
    let(:bundle_path) { mktmpdir/"Xcode.app" }

    before do
      allow(MacOS::CLT).to receive(:installed?).and_return(false)
      allow(MacOS::Xcode).to receive_messages(installed?: true, bundle_path:)
      allow(MacOS).to receive(:active_developer_dir).and_return((bundle_path/"Contents/Developer").to_s)
    end

    it "suggests selecting the Xcode bundle when the active developer directory has no xcodebuild" do
      bundle_path.mkpath

      expect(checks.check_xcode_select_path).to have_attributes(
        text:        "Your Xcode is configured with an invalid path.\n",
        remediation: have_attributes(commands: ["sudo xcode-select --switch #{bundle_path}"]),
      )
    end

    it "suggests selecting /Developer when the Xcode bundle is missing" do
      expect(checks.check_xcode_select_path&.remediation&.commands).to eq(["sudo xcode-select --switch /Developer"])
    end

    it "accepts an active developer directory containing xcodebuild" do
      FileUtils.mkdir_p bundle_path/"Contents/Developer/usr/bin"
      FileUtils.touch bundle_path/"Contents/Developer/usr/bin/xcodebuild"

      expect(checks.check_xcode_select_path).to be_nil
    end
  end
end
