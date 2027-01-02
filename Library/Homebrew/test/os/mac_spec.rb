# typed: true
# frozen_string_literal: true

require "bundle_version"
require "locale"
require "os/mac"

RSpec.describe OS::Mac do
  describe "::languages" do
    it "returns a list of all languages", :needs_mac_tools do
      expect(described_class.languages).not_to be_empty
    end

    context "without language settings for the user" do
      before do
        described_class.languages
        described_class.remove_instance_variable(:@languages)
      end

      after { described_class.remove_instance_variable(:@languages) }

      it "uses the settings for the whole system" do
        allow(Utils).to receive(:popen_read).with("defaults", "read", "-g", "AppleLanguages").and_return("")
        allow(Utils).to receive(:popen_read)
          .with("defaults", "read", "/Library/Preferences/.GlobalPreferences", "AppleLanguages")
          .and_return("(\n    \"en-GB\",\n    fr\n)\n")

        expect(described_class.languages).to eq(["en-GB", "fr"])
      end
    end
  end

  describe "::language" do
    it "returns the first item from #languages" do
      expect(described_class.language).to eq(described_class.languages.first)
    end
  end

  describe "::full_version", :integration_test do
    it "is the version in HOMEBREW_FAKE_MACOS in a new process" do
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/macos_developer_tools.rb",
                            env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "HOMEBREW_FAKE_MACOS" => "12.6" })

      expect(JSON.parse(stdout).fetch("macos_full_version")).to eq("12.6")
    end
  end

  describe "::full_version=" do
    it "replaces the full version and the version derived from it" do
      original_full_version = described_class.full_version.to_s
      described_class.full_version = "14.6.1\n"

      expect([described_class.full_version, described_class.version])
        .to eq([MacOSVersion.new("14.6.1"), MacOSVersion.new("14")])
    ensure
      described_class.full_version = original_full_version if original_full_version
    end
  end

  describe "::preferred_perl_version" do
    test_each_hash({ "13" => "5.30", "14" => "5.34" }) do |macos, perl|
      it "is #{perl} on macOS #{macos}" do
        allow(described_class).to receive(:version).and_return(MacOSVersion.new(macos))

        expect(described_class.preferred_perl_version).to eq(perl)
      end
    end
  end

  describe "::sdk_for_formula" do
    before do
      allow(OS::Mac::CLT).to receive(:installed?).and_return(true)
      { OS::Mac::CLT => :clt, OS::Mac::Xcode => :xcode }.each do |tools, source|
        allow(tools.sdk_locator).to receive(:sdk_if_applicable)
          .and_return(OS::Mac::SDK.new(MacOSVersion.new("26"), "/tmp/#{source}/MacOS.sdk", source))
      end
    end

    context "with a formula that does not require Xcode" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on arch: :arm64
        end
      end

      it "returns the Command Line Tools SDK" do
        expect(described_class.sdk_for_formula(f)&.source).to eq(:clt)
      end
    end

    context "with a formula that requires Xcode" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on :xcode
        end
      end

      it "returns the Xcode SDK" do
        expect(described_class.sdk_for_formula(f)&.source).to eq(:xcode)
      end
    end

    context "with a formula that only builds with Xcode" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on xcode: :build
        end
      end

      it "returns the Xcode SDK" do
        expect(described_class.sdk_for_formula(f)&.source).to eq(:xcode)
      end

      it "returns the Command Line Tools SDK when only runtime requirements are checked" do
        expect(described_class.sdk_for_formula(f, check_only_runtime_requirements: true)&.source).to eq(:clt)
      end
    end
  end

  describe "::sdk_path_if_needed" do
    it "is disabled in favour of ::sdk_path" do
      expect { described_class.sdk_path_if_needed }
        .to raise_error(MethodDeprecatedError,
                        /MacOS\.sdk_path_if_needed is disabled\. Use MacOS\.sdk_path instead\./)
    end

    it "still returns the SDK path to a formula loaded from a keg" do
      sdk = OS::Mac::SDK.new(MacOSVersion.new("26"), "/tmp/clt/MacOS.sdk", :clt)
      allow(OS::Mac::CLT).to receive(:installed?).and_return(true)
      allow(OS::Mac::CLT.sdk_locator).to receive(:sdk_if_applicable).and_return(sdk)
      keg_formula = HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb"

      sdk_path = RubyVM::InstructionSequence.compile("OS::Mac.sdk_path_if_needed", keg_formula.to_s).eval

      expect(sdk_path).to eq(Pathname("/tmp/clt/MacOS.sdk"))
    end
  end

  describe "::mdfind" do
    it "asks Spotlight for the bundles with any of the bundle IDs" do
      allow(Utils).to receive(:popen_read)
        .with("/usr/bin/mdfind", "kMDItemCFBundleIdentifier == sh.brew.test.first || " \
                                 "kMDItemCFBundleIdentifier == sh.brew.test.second")
        .and_return("/Applications/First.app\n/Volumes/Apps/Second.app\n")

      expect(described_class.mdfind("sh.brew.test.first", "sh.brew.test.second"))
        .to eq(["/Applications/First.app", "/Volumes/Apps/Second.app"])
    end
  end

  describe "::pkgutil_info" do
    it "returns the receipt of an installed package" do
      allow(Utils).to receive(:popen_read).with("/usr/sbin/pkgutil", "--pkg-info", "sh.brew.test.package")
                                          .and_return("package-id: sh.brew.test.package\nversion: 1.0\n")

      expect(described_class.pkgutil_info("sh.brew.test.package"))
        .to eq("package-id: sh.brew.test.package\nversion: 1.0")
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
