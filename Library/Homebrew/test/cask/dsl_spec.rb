# typed: true
# frozen_string_literal: true

RSpec.describe Cask::DSL, :cask, :no_api do
  sig { returns(Cask::Cask) }
  let(:cask) { Cask::CaskLoader.load(token) }
  let(:token) { "basic-cask" }

  describe "livecheck stanza" do
    it "may only appear once" do
      expect do
        Cask::Cask.new("test-cask") do
          livecheck { url "https://brew.sh/" }
          livecheck { url "https://brew.sh/" }
        end
      end.to raise_error(Cask::CaskInvalidError, /'livecheck' stanza may only appear once/)
    end
  end

  describe "#initialize" do
    it "defines every instance variable that stanzas set later" do
      dsl = described_class.new(cask)
      Homebrew::SimulateSystem.with(os: :tahoe) do
        dsl.on_tahoe { dsl.homepage "https://brew.sh/", browsed: "2026-01-01" }
      end
      dsl.livecheck { url "https://brew.sh/" }
      dsl.no_autobump! because: "some reason"
      dsl.deprecate! date: "2020-01-01", because: :discontinued
      dsl.disable! date: "2020-01-01", because: :discontinued

      expect(dsl.instance_variables).to eq(described_class.new(cask).instance_variables)
    end
  end

  describe "#respond_to?" do
    it "is false for stanzas that do not exist" do
      expect(described_class.new(cask)).not_to respond_to(:no_such_stanza)
    end
  end

  describe "stanzas" do
    it "lets you set url, homepage and version", :aggregate_failures do
      expect(cask.url.to_s).to eq("https://brew.sh/TestCask-1.2.3.dmg")
      expect(cask.homepage).to eq("https://brew.sh/")
      expect(cask.version.to_s).to eq("1.2.3")
    end

    it "exposes formula path helpers" do
      cask = Cask::Cask.new("formula-path-helper") do
        name formula_opt_bin("foo").to_s
      end

      expect(cask.name).to eq([(HOMEBREW_PREFIX/"opt/foo/bin").to_s])
    end

    it "exposes formula path helpers in flight blocks" do
      expect(Cask::DSL::Postflight.new(Cask::Cask.new("formula-path-helper")).formula_opt_bin("foo"))
        .to eq(HOMEBREW_PREFIX/"opt/foo/bin")
    end
  end

  describe "when a Cask includes an unknown method" do
    let(:attempt_unknown_method) do
      Cask::Cask.new("unexpected-method-cask") do
        # Deliberately calls an undefined method.
        T.unsafe(self).future_feature :not_yet_on_your_machine # rubocop:disable Sorbet/ForbidTUnsafe
      end
    end

    it "raises a CaskInvalidError" do
      expect { attempt_unknown_method }.to raise_error(
        Cask::CaskInvalidError,
        /undefined method 'future_feature' for Cask 'unexpected-method-cask'/,
      )
    end
  end

  describe "header line" do
    context "when invalid" do
      let(:token) { "invalid-header-format" }

      it "raises an error" do
        expect { cask }.to raise_error(Cask::CaskUnreadableError)
      end
    end

    context "when token does not match the file name" do
      let(:token) { "invalid-header-token-mismatch" }

      it "raises an error" do
        expect do
          cask
        end.to raise_error(Cask::CaskTokenMismatchError, /header line does not match the file name/)
      end
    end

    context "when it contains no DSL version" do
      let(:token) { "no-dsl-version" }

      it "does not require a DSL version in the header", :aggregate_failures do
        expect(cask.token).to eq("no-dsl-version")
        expect(cask.url.to_s).to eq("https://brew.sh/TestCask-1.2.3.dmg")
        expect(cask.homepage).to eq("https://brew.sh/")
        expect(cask.version.to_s).to eq("1.2.3")
      end
    end
  end

  describe "name stanza" do
    it "lets you set the full name via a name stanza" do
      cask = Cask::Cask.new("name-cask") do
        name "Proper Name"
      end

      expect(cask.name).to eq([
        "Proper Name",
      ])
    end

    it "Accepts an array value to the name stanza" do
      cask = Cask::Cask.new("array-name-cask") do
        name ["Proper Name", "Alternate Name"]
      end

      expect(cask.name).to eq([
        "Proper Name",
        "Alternate Name",
      ])
    end

    it "Accepts multiple name stanzas" do
      cask = Cask::Cask.new("multi-name-cask") do
        name "Proper Name"
        name "Alternate Name"
      end

      expect(cask.name).to eq([
        "Proper Name",
        "Alternate Name",
      ])
    end
  end

  describe "desc stanza" do
    it "lets you set the description via a desc stanza" do
      cask = Cask::Cask.new("desc-cask") do
        desc "The package's description"
      end

      expect(cask.desc).to eq("The package's description")
    end
  end

  describe "sha256 stanza" do
    it "lets you set checksum via sha256" do
      cask = Cask::Cask.new("checksum-cask") do
        sha256 "imasha2"
      end

      expect(cask.sha256).to eq("imasha2")
    end

    context "with a different arm and intel checksum" do
      before { Homebrew::SimulateSystem.os = :macos }

      let(:cask) do
        Cask::Cask.new("checksum-cask") do
          sha256 arm: "imasha2arm", intel: "imasha2intel"
        end
      end

      it "stores only the arm checksum when running on arm" do
        allow(Hardware::CPU).to receive(:type).and_return(:arm)

        expect(cask.sha256).to eq("imasha2arm")
      end

      it "stores only the intel checksum when running on intel" do
        allow(Hardware::CPU).to receive(:type).and_return(:intel)

        expect(cask.sha256).to eq("imasha2intel")
      end
    end

    context "with a checksum for only one architecture" do
      it "stores a lone intel checksum" do
        Homebrew::SimulateSystem.with(os: :macos, arch: :intel) do
          cask = Cask::Cask.new("checksum-cask") do
            sha256 intel: "imasha2intel"
          end

          expect(cask.sha256).to eq("imasha2intel")
        end
      end

      it "stores a lone x86_64 checksum" do
        Homebrew::SimulateSystem.with(os: :macos, arch: :intel) do
          cask = Cask::Cask.new("checksum-cask") do
            sha256 x86_64: "imasha2intel"
          end

          expect(cask.sha256).to eq("imasha2intel")
        end
      end
    end

    shared_context "with checksums for only one OS" do
      let(:linux_checksum_cask) do
        Cask::Cask.new("checksum-cask") do
          sha256 x86_64_linux: "imasha2intellinux", arm64_linux: "imasha2armlinux"
        end
      end
    end

    context "with checksums for only one OS" do
      include_context "with checksums for only one OS"

      it "has no checksum on macOS when only Linux checksums are set" do
        Homebrew::SimulateSystem.with(os: :macos, arch: :arm) do
          expect(linux_checksum_cask.sha256).to be_nil
        end
      end

      it "stores the matching checksum on Linux" do
        Homebrew::SimulateSystem.with(os: :linux, arch: :intel) do
          expect(linux_checksum_cask.sha256).to eq("imasha2intellinux")
        end
      end

      it "has no checksum on Linux when only macOS checksums are set" do
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          cask = Cask::Cask.new("checksum-cask") { sha256 arm: "imasha2arm", intel: "imasha2intel" }

          expect(cask.sha256).to be_nil
        end
      end

      it "has no checksum when simulating an architecture whose checksum is missing" do
        Homebrew::SimulateSystem.with(os: :macos, arch: :intel) do
          cask = Cask::Cask.new("checksum-cask") { sha256 arm: "imasha2arm", arm64_linux: "imasha2armlinux" }

          expect(cask.sha256).to be_nil
        end
      end
    end

    context "with checksums for only one OS and a missing running-architecture checksum" do
      include_context "with checksums for only one OS"

      let(:arm_cask) do
        Cask::Cask.new("checksum-cask") do
          sha256 arm64_linux: "imasha2armlinux", intel: "imasha2intel"
          depends_on arch: :arm64
        end
      end

      before { allow(Homebrew::SimulateSystem).to receive(:simulating?).and_return(false) }

      it "loads the architecture requirement" do
        Homebrew::SimulateSystem.with(os: :linux, arch: :intel) do
          expect([arm_cask.sha256, arm_cask.depends_on.arch]).to eq([nil, [{ type: :arm, bits: 64 }]])
        end
      end
    end
  end

  describe "no_autobump! stanza" do
    it "returns true if no_autobump! is not set" do
      expect(cask.autobump?).to be(true)
    end

    it "uses the explicit reason when version :latest appears first" do
      cask = Cask::Cask.new("test-cask") do
        version :latest
        no_autobump! because: :bumped_by_upstream
      end

      expect(cask).to have_attributes(autobump?: false, no_autobump_message: :bumped_by_upstream)
    end

    it "uses the explicit reason when the extract_plist strategy appears first" do
      cask = Cask::Cask.new("test-cask") do
        livecheck { strategy :extract_plist }
        no_autobump! because: :bumped_by_upstream
      end

      expect(cask.no_autobump_message).to eq(:bumped_by_upstream)
    end

    it "preserves an explicit reason when automatic exclusions appear later" do
      cask = Cask::Cask.new("test-cask") do
        no_autobump! because: :bumped_by_upstream
        version :latest
        livecheck { strategy :extract_plist }
      end

      expect(cask.no_autobump_message).to eq(:bumped_by_upstream)
    end

    it "rejects duplicate explicit reasons" do
      expect do
        Cask::Cask.new("test-cask") do
          no_autobump! because: :bumped_by_upstream
          no_autobump! because: :incompatible_version_format
        end
      end.to raise_error(Cask::CaskInvalidError, /'no_autobump!' stanza may only appear once/)
    end

    it "rejects the disabled reason in a current cask" do
      expect do
        Cask::Cask.new("test-cask") do
          no_autobump! because: :requires_manual_review
        end
      end.to raise_error(ArgumentError, /'because' argument/)
    end

    it "loads the disabled reason from installed cask metadata" do
      caskfile = mktmpdir/"test-cask.rb"
      caskfile.dirname.mkpath
      caskfile.write <<~RUBY
        cask "test-cask" do
          no_autobump! because: :requires_manual_review
        end
      RUBY

      expect(Cask::CaskLoader::FromInstalledPathLoader.new(caskfile).load(config: nil).no_autobump_message)
        .to eq(:requires_manual_review)
    end

    it "rejects an unknown reason in a current cached cask" do
      caskfile = write_test_file(Cask::Cache.path/"test-cask.rb", <<~RUBY)
        cask "test-cask" do
          no_autobump! because: :unknown_reason
        end
      RUBY

      expect do
        Cask::CaskLoader.from_path(caskfile)
      end.to raise_error(Cask::CaskUnreadableError, /'because' argument/)
    end

    context "when no_autobump! is set" do
      let(:cask) do
        Cask::Cask.new("checksum-cask") do
          no_autobump! because: "some reason"
        end
      end

      it "returns false" do
        expect(cask).to have_attributes(autobump?: be(false), no_autobump_message: "some reason")
      end
    end

    context "when used in an unofficial tap" do
      it "raises an error" do
        expect do
          Cask::Cask.new("test-cask", tap: Tap.fetch("someone", "repo")) do
            no_autobump! because: "some reason"
          end
        end.to raise_error(Cask::CaskInvalidError, /official Homebrew taps/)
      end

      it "does not raise for internal no_autobump! usage from common DSL stanzas" do
        expect do
          Cask::Cask.new("test-cask", tap: Tap.fetch("someone", "repo")) do
            version :latest
            url "https://brew.sh/TestCask.dmg"
            livecheck do
              url "https://brew.sh/TestCask.plist"
              strategy :extract_plist
            end
          end
        end.not_to raise_error
      end
    end
  end

  describe "no_autobump! stanza when used in an unofficial tap" do
    it "raises an error" do
      expect do
        Cask::Cask.new("test-cask", tap: Tap.fetch("someone", "repo")) do
          no_autobump! because: "some reason"
        end
      end.to raise_error(Cask::CaskInvalidError, /official Homebrew taps/)
    end

    context "with common DSL stanzas" do
      let(:test_cask) do
        Cask::Cask.new("test-cask", tap: Tap.fetch("someone", "repo")) do
          version :latest
          url "https://brew.sh/TestCask.dmg"
          livecheck do
            url "https://brew.sh/TestCask.plist"
            strategy :extract_plist
          end
        end
      end

      it "allows internal no_autobump! usage" do
        expect { test_cask }.not_to raise_error
      end
    end
  end

  describe "language stanza when language is set explicitly" do
    subject(:cask) do
      Cask::Cask.new("cask-with-apps") do
        language "zh" do
          sha256 "abc123"
          "zh-CN"
        end

        language "en", default: true do
          sha256 "xyz789"
          "en-US"
        end

        url "https://example.org/#{language}.zip"
      end
    end

    matcher :be_the_chinese_version do
      match do |cask|
        expect(cask.language).to eq("zh-CN")
        expect(cask.sha256).to eq("abc123")
        expect(cask.url.to_s).to eq("https://example.org/zh-CN.zip")
      end
    end

    matcher :be_the_english_version do
      match do |cask|
        expect(cask.language).to eq("en-US")
        expect(cask.sha256).to eq("xyz789")
        expect(cask.url.to_s).to eq("https://example.org/en-US.zip")
      end
    end

    let(:languages) { [] }

    before do
      config = cask.config
      config.languages = languages
      cask.config = config
    end

    describe "to 'zh'" do
      let(:languages) { ["zh"] }

      it { is_expected.to be_the_chinese_version }
    end

    describe "to 'zh-XX'" do
      let(:languages) { ["zh-XX"] }

      it { is_expected.to be_the_chinese_version }
    end

    describe "to 'en'" do
      let(:languages) { ["en"] }

      it { is_expected.to be_the_english_version }
    end

    describe "to 'xx-XX'" do
      let(:languages) { ["xx-XX"] }

      it { is_expected.to be_the_english_version }
    end

    describe "to 'xx-XX,zh,en'" do
      let(:languages) { ["xx-XX", "zh", "en"] }

      it { is_expected.to be_the_chinese_version }
    end

    describe "to 'xx-XX,en-US,zh'" do
      let(:languages) { ["xx-XX", "en-US", "zh"] }

      it { is_expected.to be_the_english_version }
    end
  end

  describe "language stanza" do
    it "returns an empty array if no languages are specified" do
      cask = lambda do
        Cask::Cask.new("cask-with-apps") { url "https://example.org/file.zip" }
      end

      expect(cask.call.languages).to be_empty
    end

    describe "available languages" do
      let(:test_cask) do
        lambda do
          Cask::Cask.new("cask-with-apps") do
            language "zh" do
              sha256 "abc123"
              "zh-CN"
            end

            language "en-US", default: true do
              sha256 "xyz789"
              "en-US"
            end

            url "https://example.org/file.zip"
          end
        end
      end

      it "returns an array of available languages" do
        expect(test_cask.call.languages).to eq(["zh", "en-US"])
      end
    end

    it "rejects a second default language" do
      expect do
        Cask::Cask.new("two-default-languages") do
          language("zh", default: true) { "zh-CN" }
          language("en", default: true) { "en-US" }
        end
      end.to raise_error(Cask::CaskInvalidError, /Only one default language may be defined/)
    end

    it "requires a block for each language" do
      expect { Cask::Cask.new("language-without-block") { language "en" } }
        .to raise_error(Cask::CaskInvalidError, /No block given to language stanza/)
    end

    it "requires a default language" do
      expect do
        Cask::Cask.new("no-default-language") do
          language("zh") { "zh-CN" }
          url "https://example.org/#{language}.zip"
        end
      end.to raise_error(Cask::CaskInvalidError, /No default language specified/)
    end
  end

  describe "app stanza" do
    it "names the stanza when its options are invalid" do
      expect { Cask::Cask.new("invalid-app-option") { app "Foo.app", colour: "red" } }
        .to raise_error(Cask::CaskInvalidError, /invalid 'app' stanza: Unknown key: :colour/)
    end

    it "allows you to specify app stanzas" do
      cask = Cask::Cask.new("cask-with-apps") do
        app "Foo.app"
        app "Bar.app"
      end

      expect(cask.artifacts.map(&:to_s)).to eq(["Foo.app (App)", "Bar.app (App)"])
    end

    it "allow app stanzas to be empty" do
      cask = Cask::Cask.new("cask-with-no-apps")
      expect(cask.artifacts).to be_empty
    end
  end

  describe "caveats stanza" do
    it "allows caveats to be specified via a method define", :aggregate_failures do
      cask = Cask::Cask.new("plain-cask")

      expect(cask.caveats).to be_empty

      cask = Cask::Cask.new("cask-with-caveats") do
        def caveats
          <<~EOS
            When you install this Cask, you probably want to know this.
          EOS
        end
      end

      expect(cask.caveats).to eq("When you install this Cask, you probably want to know this.\n")
    end
  end

  describe "pkg stanza" do
    it "allows installable pkgs to be specified" do
      cask = Cask::Cask.new("cask-with-pkgs") do
        pkg "Foo.pkg"
        pkg "Bar.pkg"
      end

      expect(cask.artifacts.map(&:to_s)).to eq(["Foo.pkg (Pkg)", "Bar.pkg (Pkg)"])
    end
  end

  describe "url stanza" do
    let(:token) { "invalid-two-url" }

    it "prevents defining multiple urls" do
      expect { cask }.to raise_error(Cask::CaskInvalidError, /'url' stanza may only appear once/)
    end

    it "deprecates the verified parameter for tap casks" do
      expect do
        Cask::Cask.new("legacy-verified") do
          url "https://cdn.example.com/app.dmg", verified: "cdn.example.com/"
        end
      end.to raise_error(MethodDeprecatedError, /verified/)
    end
  end

  describe "homepage stanza" do
    let(:token) { "invalid-two-homepage" }

    it "clears the browser check when a platform overrides the homepage" do
      Homebrew::SimulateSystem.with(os: :macos) do
        cask = Cask::Cask.new("homepage-override") do
          homepage "https://brew.sh/", browsed: "2026-07-26"
          on_macos { homepage "https://docs.brew.sh/" }
        end
        expect(cask.homepage_browsed).to be_nil
      end
    end

    it "prevents defining multiple homepages" do
      expect { cask }.to raise_error(Cask::CaskInvalidError, /'homepage' stanza may only appear once/)
    end

    it "records when a human browsed the homepage" do
      cask = Cask::Cask.new("cask-with-browsed-homepage") do
        homepage "https://brew.sh/", browsed: "2026-07-26"
      end

      expect(cask.homepage_browsed).to eq(Date.new(2026, 7, 26))
    end

    it "requires a homepage URL when a human browser check is specified" do
      expect do
        Cask::Cask.new("cask-without-homepage") do
          homepage browsed: "2026-07-26"
        end
      end.to raise_error(Cask::CaskInvalidError, /`browsed` requires a homepage URL/)
    end
  end

  describe "version stanza" do
    let(:token) { "invalid-two-version" }

    it "prevents defining multiple versions" do
      expect { cask }.to raise_error(Cask::CaskInvalidError, /'version' stanza may only appear once/)
    end

    it "prevents overriding the version twice in one OS block" do
      expect do
        Homebrew::SimulateSystem.with(os: :macos) do
          Cask::Cask.new("version-overridden-twice") do
            on_macos do
              version "1.0"
              version "2.0"
            end
          end
        end
      end.to raise_error(Cask::CaskInvalidError, /'version' stanza may only be overridden once/)
    end

    it "refuses a symbol other than :latest" do
      expect { Cask::Cask.new("invalid-version-symbol") { version :newest } }
        .to raise_error(Cask::CaskInvalidError, /invalid 'version' value: :newest/)
    end
  end

  describe "container stanza" do
    it "names the stanza when the container type is unknown" do
      expect { Cask::Cask.new("invalid-container-type") { container type: :unknown } }
        .to raise_error(Cask::CaskInvalidError, /'container' stanza failed with: invalid container type: :unknown/)
    end
  end

  describe "arch stanza" do
    let(:token) { "invalid-two-arch" }

    it "prevents defining multiple arches" do
      expect { cask }.to raise_error(Cask::CaskInvalidError, /'arch' stanza may only appear once/)
    end

    context "when no intel value is specified" do
      let(:token) { "arch-arm-only" }

      it "returns the value when running on arm" do
        allow(Hardware::CPU).to receive(:type).and_return(:arm)

        expect(cask.url.to_s).to eq "file://#{TEST_FIXTURE_DIR}/cask/caffeine-arm.zip"
      end

      it "defaults the other architecture to nil when no arrays are supplied on Intel" do
        allow(Hardware::CPU).to receive(:type).and_return(:intel)

        expect(cask.url.to_s).to eq "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
      end
    end
  end

  describe "depends_on stanza" do
    let(:token) { "invalid-depends-on-key" }

    it "refuses to load with an invalid depends_on key" do
      expect { cask }.to raise_error(Cask::CaskInvalidError)
    end

    it "refuses a requirement that is not an operating system" do
      expect { Cask::Cask.new("invalid-depends-on-value") { depends_on :windows } }
        .to raise_error(Cask::CaskInvalidError, /invalid 'depends_on' value: :windows/)
    end

    it "refuses bare :macos together with a macOS version" do
      expect { Cask::Cask.new("conflicting-macos-forms") { depends_on :macos, maximum_macos: :tahoe } }
        .to raise_error(Cask::CaskInvalidError, /`depends_on :macos` cannot be combined with another macOS/)
    end
  end

  describe "depends_on formula" do
    context "with one Formula" do
      let(:token) { "with-depends-on-formula" }

      it "allows depends_on formula to be specified" do
        expect(cask.depends_on.formula).not_to be_nil
      end
    end

    context "with multiple Formulae" do
      let(:token) { "with-depends-on-formula-multiple" }

      it "allows multiple depends_on formula to be specified" do
        expect(cask.depends_on.formula).not_to be_nil
      end
    end
  end

  describe "depends_on cask" do
    context "with a single cask" do
      let(:token) { "with-depends-on-cask" }

      it "is allowed" do
        expect(cask.depends_on.cask).not_to be_nil
      end
    end

    context "when specifying multiple" do
      let(:token) { "with-depends-on-cask-multiple" }

      it "is allowed" do
        expect(cask.depends_on.cask).not_to be_nil
      end
    end
  end

  describe "depends_on macos" do
    context "when bare :macos is used without a version" do
      let(:token) { "with-depends-on-macos-bare" }

      it "creates a MacOSRequirement without a version" do
        macos_requirement = cask.depends_on.macos
        expect(macos_requirement).to be_a(MacOSRequirement).and have_attributes(version_specified?: be(false),
                                                                                to_h:               {})
      end
    end

    context "when a symbol is used" do
      let(:token) { "with-depends-on-macos-symbol" }

      it "creates a minimum MacOSRequirement" do
        expect(cask.depends_on.macos).to eq(MacOSRequirement.new([:big_sur], comparator: ">="))
      end
    end

    context "when the depends_on macos value is invalid" do
      let(:token) { "invalid-depends-on-macos-bad-release" }

      it "refuses to load" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end

    context "when there are conflicting depends_on macos forms" do
      let(:token) { "invalid-depends-on-macos-conflicting-forms" }

      it "refuses to load" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end

    context "when bare macOS and a block-scoped macOS version are used" do
      it "allows the active block to provide the macOS version" do
        Homebrew::SimulateSystem.with(os: :tahoe, arch: :intel) do
          cask = Cask::Cask.new("with-block-scoped-macos-version") do
            depends_on :macos

            on_intel do
              depends_on macos: :ventura
            end
          end

          expect(cask.depends_on).to have_attributes(
            macos:           eq(MacOSRequirement.new([:ventura], comparator: ">=")),
            requires_macos?: be(true),
          )
        end
      end
    end

    context "when only an arch block declares the macOS version" do
      let(:arm_cask) do
        Cask::Cask.new("with-arch-scoped-macos-version") do
          on_arm { depends_on macos: :ventura }
          on_intel { depends_on macos: :monterey }
        end
      end

      it "requires macOS because arch blocks are evaluated on every OS" do
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          expect(arm_cask.depends_on.requires_macos?).to be true
        end
      end
    end
  end

  describe "depends_on linux" do
    it "allows an OS-scoped Linux requirement alongside a top-level one" do
      Homebrew::SimulateSystem.with(os: :linux) do
        cask = Cask::Cask.new("linux-only") do
          depends_on :linux
          on_linux { depends_on :linux }
        end
        expect(cask.supports_macos?).to be(false)
      end
    end

    context "when bare :linux is used" do
      let(:token) { "with-depends-on-linux-bare" }

      it "creates a LinuxRequirement" do
        expect(cask.depends_on.linux).to be_a(LinuxRequirement)
      end
    end

    context "when macOS and Linux are both required" do
      let(:token) { "invalid-depends-on-macos-and-linux" }

      it "refuses to load" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end
  end

  describe "depends_on maximum_macos" do
    context "when a symbol is used" do
      let(:token) { "with-depends-on-maximum-macos" }

      it "creates a maximum MacOSRequirement" do
        expect(cask.depends_on.maximum_macos).to eq(MacOSRequirement.new([:tahoe], comparator: "<="))
      end
    end

    context "when a deprecated string comparator is used" do
      let(:token) { "invalid-depends-on-maximum-macos-comparator" }

      it "refuses to load" do
        expect { cask }.to raise_error(MethodDeprecatedError)
      end
    end

    context "when multiple values are used" do
      let(:token) { "invalid-depends-on-maximum-macos-array" }

      it "refuses to load" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end

    context "when deprecated forms only warn" do
      before { Homebrew.raise_deprecation_exceptions = false }

      it "refuses an unknown macOS release" do
        expect { Cask::Cask.new("unknown-maximum-macos") { depends_on maximum_macos: :no_such_release } }
          .to raise_error(Cask::CaskInvalidError, /invalid 'depends_on maximum_macos' value: unknown or unsupported/)
          .and output(/strict symbol format/).to_stderr
      end

      it "refuses a comparator other than `<=`" do
        expect { Cask::Cask.new("minimum-as-maximum-macos") { depends_on maximum_macos: ">= :sonoma" } }
          .to raise_error(Cask::CaskInvalidError, /must use the '<=' comparator/)
          .and output(/string comparison format/).to_stderr
      end
    end
  end

  describe "depends_on arch" do
    context "when valid" do
      let(:token) { "with-depends-on-arch" }

      it "is allowed to be specified" do
        expect(cask.depends_on.arch).not_to be_nil
      end
    end

    context "with invalid depends_on arch value" do
      let(:token) { "invalid-depends-on-arch-value" }

      it "refuses to load" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end
  end

  describe "conflicts_with cask" do
    let(:local_caffeine) do
      Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    end

    let(:with_conflicts_with) do
      Cask::CaskLoader.from_path(cask_path("with-conflicts-with"))
    end

    it "raises an error when a conflicting cask is already installed", :aggregate_failures do
      InstallHelper.stub_cask_installation(local_caffeine)

      expect(local_caffeine).to be_installed

      expect { Cask::Installer.new(with_conflicts_with).install }
        .to raise_error(Cask::CaskConflictError, "Cask 'with-conflicts-with' conflicts with 'local-caffeine'.")

      expect(with_conflicts_with).not_to be_installed
    end

    context "with an uninstalled conflicting cask from an untrusted tap" do
      subject(:test_tap) { Tap.fetch("thirdparty", "foo") }

      let(:test_cask) do
        tap = test_tap
        Cask::Cask.new("requested-cask", tap:) do
          version "1.0"
          conflicts_with cask: [
            "#{tap}/conflicting-cask",
            "#{tap}/missing-cask",
          ]
        end
      end

      before do
        write_test_file(test_tap.cask_dir/"conflicting-cask.rb", <<~RUBY)
          cask "conflicting-cask" do
            version "1.0"
          end
        RUBY

        test_cask

        Homebrew::Trust.trust!(:cask, "#{test_tap}/requested-cask")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "ignores the conflict", :aggregate_failures, :trust_store do
        expect { Cask::Installer.new(test_cask).check_conflicts }.not_to raise_error
        expect(Cask::Installer.new(test_cask).installed_conflicts).to be_empty
      end
    end

    context "with an installed conflicting cask in an untrusted tap" do
      subject(:conflicting_tap) { Tap.fetch("thirdparty", "foo") }

      let(:requested_cask) do
        tap = conflicting_tap
        Cask::Cask.new("requested-cask", tap:) do
          version "1.0"
          conflicts_with cask: "#{tap}/conflicting-cask"
        end
      end

      before do
        tap = conflicting_tap
        write_test_file(tap.cask_dir/"conflicting-cask.rb", <<~RUBY)
          raise "untrusted tap cask evaluated"
        RUBY

        installed_cask_dir = Cask::Caskroom.path/"conflicting-cask/.metadata/1.0/20250101000000.000/Casks"
        installed_cask_dir.mkpath
        (installed_cask_dir/"conflicting-cask.rb").write <<~RUBY
          raise "untrusted installed cask evaluated"
        RUBY
        requested_cask
        Homebrew::Trust.trust!(:cask, "#{tap}/requested-cask")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "raises without loading the untrusted cask", :aggregate_failures,
         :trust_store do
        expect { Cask::Installer.new(requested_cask).check_conflicts }
          .to raise_error(Cask::CaskConflictError, "Cask 'requested-cask' conflicts with 'conflicting-cask'.")
        expect(Cask::Installer.new(requested_cask).installed_conflicts).to eq(["#{conflicting_tap}/conflicting-cask"])
      end
    end
  end

  describe "conflicts_with stanza" do
    context "when valid" do
      let(:token) { "with-conflicts-with" }

      it "allows conflicts_with stanza to be specified" do
        expect(cask.conflicts_with.to_h).to eq({ cask: ["local-caffeine"] })
      end
    end

    context "when specified multiple times" do
      let(:token) { "with-conflicts-with-multiple" }

      test_each([:macos, :linux]) do |os|
        it "merges and deduplicates all conflicts_with stanzas on #{os}" do
          Homebrew::SimulateSystem.with(os:) do
            expect(cask.conflicts_with.to_h)
              .to match({ cask: contain_exactly("local-caffeine", "with-caffeine", "#{os}-caffeine") })
          end
        end
      end
    end

    context "with invalid conflicts_with key" do
      let(:token) { "invalid-conflicts-with-key" }

      it "refuses to load invalid conflicts_with key" do
        expect { cask }.to raise_error(Cask::CaskInvalidError)
      end
    end
  end

  describe "installer stanza" do
    context "when script" do
      let(:token) { "with-installer-script" }

      it "allows installer script to be specified", :aggregate_failures do
        installers = cask.artifacts.grep(Cask::Artifact::Installer)
        expect(installers.map(&:path)).to eq([Pathname("/usr/bin/true"), Pathname("/usr/bin/false")])
        expect(installers.map { |installer| installer.args[:args] }).to eq([["--flag"], ["--flag"]])
      end
    end

    context "when manual" do
      let(:token) { "with-installer-manual" }

      it "allows installer manual to be specified" do
        installer = cask.artifacts.first
        expect(installer).to have_attributes(manual_install: be(true), path: eq(Pathname("Caffeine.app")))
      end
    end
  end

  describe "stage_only stanza" do
    context "when there is no other activatable artifact" do
      let(:token) { "stage-only" }

      it "allows stage_only stanza to be specified" do
        expect(cask.artifacts).to contain_exactly a_kind_of Cask::Artifact::StageOnly
      end
    end

    context "when there is are activatable artifacts" do
      let(:token) { "invalid-stage-only-conflict" }

      it "prevents specifying stage_only" do
        expect { cask }.to raise_error(Cask::CaskInvalidError, /'stage_only' must be the only activatable artifact/)
      end
    end
  end

  describe "auto_updates stanza" do
    let(:token) { "auto-updates" }

    it "allows auto_updates stanza to be specified" do
      expect(cask.auto_updates).to be true
    end
  end

  describe "#appdir" do
    context "with interpolation of the appdir in stanzas" do
      let(:token) { "appdir-interpolation" }

      it "is allowed" do
        expect(cask.artifacts.grep(Cask::Artifact::Relocated).first&.source).to eq(cask.config.appdir/"some/path")
      end
    end

    it "does not include a trailing slash" do
      config = Cask::Config.new(explicit: {
        appdir: "/Applications/",
      })

      cask = Cask::Cask.new("appdir-trailing-slash", config:) do
        binary "#{appdir}/some/path"
      end

      expect(cask.artifacts.grep(Cask::Artifact::Relocated).first&.source).to eq(Pathname("/Applications/some/path"))
    end
  end

  describe "#os_version" do
    it "returns the full macOS version", :needs_macos do
      expect(described_class.new(cask).os_version).to eq(MacOS.full_version)
    end

    it "is unknown on a generic OS", :needs_generic_os do
      expect(described_class.new(cask).os_version).to be_nil
    end
  end

  describe "#artifacts" do
    let(:test_cask) do
      Cask::Cask.new("appdir-trailing-slash") do
        postflight_steps { next }

        preflight_steps { next }

        binary "binary"

        app "App.app"
      end
    end

    it "sorts artifacts according to the preferable installation order" do
      expect(test_cask.artifacts.map { |artifact| artifact.class.dsl_key }).to eq [
        :preflight_steps,
        :app,
        :binary,
        :postflight_steps,
      ]
    end
  end

  describe "rename stanza" do
    it "allows setting single rename operation" do
      cask = Cask::Cask.new("rename-cask") do
        rename "Source*.pkg", "Target.pkg"
      end

      expect([cask.rename.length, cask.rename.fetch(0).from,
              cask.rename.fetch(0).to]).to eq([1, "Source*.pkg", "Target.pkg"])
    end

    context "with multiple rename operations" do
      let(:test_cask) do
        Cask::Cask.new("multi-rename-cask") do
          rename "App*.pkg", "App.pkg"
          rename "Doc*.dmg", "Doc.dmg"
        end
      end

      it "allows setting all the operations", :aggregate_failures do
        expect(test_cask.rename.length).to eq(2)
        expect(test_cask.rename.fetch(0).from).to eq("App*.pkg")
        expect(test_cask.rename.fetch(0).to).to eq("App.pkg")
        expect(test_cask.rename.last.from).to eq("Doc*.dmg")
        expect(test_cask.rename.last.to).to eq("Doc.dmg")
      end
    end
  end
end
