# typed: strict
# frozen_string_literal: true

require "os/mac/xcode"

RSpec.describe OS::Mac::Xcode, :needs_macos do
  # The developer tools are memoised for the life of a process, so a new one reports them.
  sig { params(args: String, env: T::Hash[String, String]).returns(T::Hash[String, T.nilable(T.any(String, T::Boolean))]) }
  def developer_tools_in_new_process(*args, env: {})
    stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/macos_developer_tools.rb", *args,
                          env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR }.merge(env))
    JSON.parse(stdout)
  end

  describe ".prefix", :integration_test do
    it "is inside the Xcode bundle when the Command Line Tools are selected" do
      xcode_developer_directory = described_class.bundle_path&.join("Contents/Developer")&.to_s

      expect(developer_tools_in_new_process(env: { "DEVELOPER_DIR" => OS::Mac::CLT::PKG_PATH }).fetch("xcode_prefix"))
        .to eq(xcode_developer_directory)
    end
  end

  describe ".version", :integration_test do
    it "is null when the selected developer directory has no Xcode", :needs_mac_tools do
      developer_directory = mktmpdir/"Developer"
      developer_directory.mkpath

      expect(developer_tools_in_new_process(env: { "DEVELOPER_DIR" => developer_directory.to_s }))
        .to include("xcode_prefix" => developer_directory.to_s, "xcode_version_null" => true)
    end
  end

  context "without memoised developer tools" do
    sig { void }
    def forget_developer_tools
      { described_class => [:@prefix, :@version], OS::Mac::CLT => [:@version] }.each do |tools, memos|
        memos.each { |memo| tools.remove_instance_variable(memo) if tools.instance_variable_defined?(memo) }
      end
    end

    before { forget_developer_tools }
    after { forget_developer_tools }

    it "has the selected developer directory as its prefix" do
      developer_directory = mktmpdir
      allow(OS::Mac).to receive(:active_developer_dir).and_return("#{developer_directory}/")

      expect(described_class.prefix).to eq(developer_directory)
    end

    test_each([OS::Mac::Xcode, OS::Mac::CLT]) do |tools|
      it "reports the detected version of #{tools}" do
        allow(tools).to receive(:detect_version).and_return("16.2")

        expect(tools.version).to eq(Version.new("16.2"))
      end
    end
  end

  test_each([OS::Mac::Xcode, OS::Mac::CLT]) do |tools|
    it "finds #{tools} below the minimum version only when it is older" do
      below_minimum = ["15.4", "16.0"].map do |version|
        allow(tools).to receive_messages(installed?: true, minimum_version: "16.0", version: Version.new(version))
        tools.below_minimum_version?
      end

      expect(below_minimum).to eq([true, false])
    end
  end

  describe ".outdated?" do
    it "is only true for a version older than the latest" do
      outdated = ["16.3", "16.4"].map do |version|
        allow(described_class).to receive_messages(installed?: true, latest_version: "16.4",
                                                   version: Version.new(version))
        described_class.outdated?
      end

      expect(outdated).to eq([true, false])
    end
  end

  describe ".latest_version" do
    test_each_hash({ "27" => "27.0", "26" => "27.0", "15" => "26.3", "14" => "16.2",
                    "13" => "15.2", "12" => "14.2", "11" => "13.2.1" }) do |macos, xcode|
      it "recommends Xcode #{xcode} on macOS #{macos}" do
        allow(Hardware::CPU).to receive(:physical_cpu_arm64?).and_return(true)

        expect(described_class.latest_version(macos: MacOSVersion.new(macos))).to eq(xcode)
      end
    end

    it "caps Xcode at 26.6 on Intel Tahoe" do
      allow(Hardware::CPU).to receive_messages(intel?: true, physical_cpu_arm64?: false)

      expect(described_class.latest_version(macos: MacOSVersion.new("26"))).to eq("26.6")
    end

    it "recommends Xcode 27 under Rosetta on Tahoe" do
      allow(Hardware::CPU).to receive_messages(intel?: true, physical_cpu_arm64?: true)

      expect(described_class.latest_version(macos: MacOSVersion.new("26"))).to eq("27.0")
    end

    it "caps Xcode for an Intel Tahoe target on Apple silicon" do
      allow(Hardware::CPU).to receive(:physical_cpu_arm64?).and_return(true)

      expect(described_class.latest_version(macos: MacOSVersion.new("26"), arm64: false)).to eq("26.6")
    end

    it "recommends Xcode 27 for an Apple silicon Tahoe target on Intel" do
      allow(Hardware::CPU).to receive(:physical_cpu_arm64?).and_return(false)

      expect(described_class.latest_version(macos: MacOSVersion.new("26"), arm64: true)).to eq("27.0")
    end
  end

  describe ".toolchain_path" do
    it "is the default toolchain inside the Xcode prefix" do
      allow(described_class).to receive(:prefix).and_return(Pathname("/Xcode.app/Contents/Developer"))

      expect(described_class.toolchain_path)
        .to eq(Pathname("/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain"))
    end
  end

  describe ".bundle_path" do
    it "uses the default location when it exists" do
      default_bundle_path = mktmpdir
      stub_const("OS::Mac::Xcode::DEFAULT_BUNDLE_PATH", default_bundle_path)

      expect(described_class.bundle_path).to eq(default_bundle_path)
    end

    it "asks Spotlight when the default location is missing" do
      stub_const("OS::Mac::Xcode::DEFAULT_BUNDLE_PATH", mktmpdir/"Xcode.app")
      allow(OS::Mac).to receive(:app_with_bundle_id).with("com.apple.dt.Xcode", "com.apple.Xcode")
                                                    .and_return(Pathname("/Volumes/Tools/Xcode.app"))

      expect(described_class.bundle_path).to eq(Pathname("/Volumes/Tools/Xcode.app"))
    end
  end

  describe ".sdk_path" do
    it "returns the path of the applicable SDK" do
      version = MacOSVersion.new("15")
      sdk = OS::Mac::SDK.new(version, "/Xcode/SDKs/MacOSX15.sdk", :xcode)
      allow(described_class.sdk_locator).to receive(:sdk_if_applicable).with(version).and_return(sdk)

      expect(described_class.sdk_path(version)).to eq(Pathname("/Xcode/SDKs/MacOSX15.sdk"))
    end

    it "returns nil without an applicable SDK" do
      allow(described_class.sdk_locator).to receive(:sdk_if_applicable).with(nil).and_return(nil)

      expect(described_class.sdk_path).to be_nil
    end
  end

  describe ".installation_instructions" do
    it "points to the App Store on released macOS" do
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("15"))

      expect(described_class.installation_instructions).to eq("Xcode can be installed from the App Store.\n")
    end

    it "points to the Apple Developer downloads on prerelease macOS" do
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED))

      expect(described_class.installation_instructions).to eq <<~EOS
        Xcode can be installed from:
          https://developer.apple.com/download/all/
      EOS
    end
  end

  describe ".update_instructions" do
    it "points to the Apple Developer downloads on prerelease macOS" do
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED))

      expect(described_class.update_instructions).to eq <<~EOS
        Xcode can be updated from:
          https://developer.apple.com/download/all/
      EOS
    end
  end

  describe ".minimum_version" do
    test_each_hash({ "26" => "26.0", "15" => "16.0", "14" => "15.0", "13" => "14.1",
                     "12" => "13.1", "11" => "12.2" }) do |macos, xcode|
      it "requires Xcode #{xcode} on macOS #{macos}" do
        allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(macos))

        expect(described_class.minimum_version).to eq(xcode)
      end
    end
  end

  describe ".detect_version" do
    it "does not infer a version from the Command Line Tools" do
      allow(described_class).to receive_messages(installed?: false, prefix: nil)
      allow(OS::Mac::CLT).to receive(:installed?).and_return(true)

      expect(described_class.detect_version).to be_nil
    end

    it "loads Plist when version.plist exists" do
      contents = mktmpdir/"Contents"
      contents.mkpath
      (contents/"version.plist").write <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
          <dict>
            <key>CFBundleShortVersionString</key>
            <string>26.3</string>
          </dict>
        </plist>
      XML
      allow(described_class).to receive_messages(installed?: true, prefix: contents/"Developer")
      allow(OS::Mac::CLT).to receive(:installed?).and_return(false)

      expect(described_class.detect_version).to eq("26.3")
    end

    context "without version.plist" do
      sig { params(script: String).void }
      def stub_xcodebuild(script)
        xcodebuild = mktmpdir/"Contents/Developer/usr/bin/xcodebuild"
        xcodebuild.dirname.mkpath
        xcodebuild.write "#!/bin/sh\n#{script}\n"
        xcodebuild.chmod 0755
        # Keep `which("xcodebuild")` away from the real Xcode.
        ENV["PATH"] = xcodebuild.dirname.to_s
        allow(described_class).to receive(:prefix).and_return(xcodebuild.dirname.parent.parent)
      end

      it "reads the version from xcodebuild" do
        stub_xcodebuild "echo Xcode 16.2; echo Build version 16C5032a"

        expect(described_class.detect_version).to eq("16.2")
      end

      it "ignores a failing xcodebuild" do
        stub_xcodebuild "echo Xcode 16.2; exit 1"

        expect(described_class.detect_version).to be_nil
      end
    end
  end

  describe OS::Mac::CLT do
    describe ".version", :integration_test do
      it "is null without a package receipt" do
        expect(developer_tools_in_new_process("--without-package-receipts").fetch("clt_version_null")).to be(true)
      end
    end

    describe ".reinstall_instructions" do
      it "recommends a released Command Line Tools version on Ventura" do
        allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("13"))

        expect(described_class.reinstall_instructions).to include("Command Line Tools for Xcode 15.1.\n")
      end
    end

    describe ".installed?" do
      it "detects Command Line Tools without a package receipt" do
        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with("#{OS::Mac::CLT::PKG_PATH}/usr/bin/clang").and_return(true)
        allow(MacOS).to receive(:pkgutil_info).and_return("")

        expect(described_class.installed?).to be true
      end
    end

    describe ".update_instructions" do
      it "recommends Software Update on prerelease macOS" do
        allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED))

        expect(described_class.update_instructions).to include("Update them from Software Update in System Settings.")
      end
    end

    describe ".sdk_path" do
      it "returns the path of the applicable SDK" do
        version = MacOSVersion.new("15")
        sdk = OS::Mac::SDK.new(version, "/CommandLineTools/SDKs/MacOSX15.sdk", :clt)
        allow(described_class.sdk_locator).to receive(:sdk_if_applicable).with(version).and_return(sdk)

        expect(described_class.sdk_path(version)).to eq(Pathname("/CommandLineTools/SDKs/MacOSX15.sdk"))
      end
    end

    describe ".installation_instructions" do
      it "points to the Apple Developer downloads on prerelease macOS" do
        allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED))

        expect(described_class.installation_instructions).to eq <<~EOS
          Install the Command Line Tools for Xcode #{HOMEBREW_MACOS_NEWEST_UNSUPPORTED} from:
            https://developer.apple.com/download/all/
        EOS
      end
    end

    describe ".installation_then_reinstall_instructions" do
      it "explains how to install and then reinstall the Command Line Tools" do
        allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new("13"))

        expect(described_class.installation_then_reinstall_instructions).to eq <<~EOS
          Install the Command Line Tools:
            xcode-select --install

          If that doesn't resolve your issues, run:
            sudo rm -rf /Library/Developer/CommandLineTools
            sudo xcode-select --install

          Alternatively, manually download them from:
            https://developer.apple.com/download/all/.
          You should download the Command Line Tools for Xcode 15.1.

        EOS
      end
    end

    describe ".latest_clang_version" do
      test_each_hash({ "13" => "1500.1.0.2.5", "11" => "1300.0.29.30" }) do |macos, clang|
        it "is #{clang} on macOS #{macos}" do
          expect(described_class.latest_clang_version(macos: MacOSVersion.new(macos))).to eq(clang)
        end
      end
    end

    describe ".minimum_version" do
      test_each_hash({ "26" => "26.0.0", "15" => "16.0.0", "14" => "15.0.0", "13" => "14.0.0",
                       "12" => "13.0.0", "11" => "12.5.0" }) do |macos, clt|
        it "requires Command Line Tools #{clt} on macOS #{macos}" do
          allow(OS::Mac).to receive(:version).and_return(MacOSVersion.new(macos))

          expect(described_class.minimum_version).to eq(clt)
        end
      end
    end
  end
end
