# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Cask, :cask do
  let(:cask) { described_class.new("versioned-cask") }

  def write_auto_updates_cask(path, version:, artifacts:, token: "auto-updates-bundle-check")
    path.write <<~RUBY
      cask "#{token}" do
        version "#{version}"
        sha256 "5633c3a0f2e572cbf021507dec78c50998b398c343232bdfc7e26221d0a5db4d"

        url "file://#{TEST_FIXTURE_DIR}/cask/MyFancyApp.zip"
        homepage "https://brew.sh/MyFancyApp"

        auto_updates true

        #{artifacts.join("\n  ")}
      end
    RUBY

    Cask::CaskLoader.from_path(path)
  end

  describe ".compare_numeric_prefixes" do
    it "orders versions by the first different numeric segment" do
      expect(described_class.compare_numeric_prefixes(["2", "10", "beta"], ["2", "9", "rc"])).to eq(1)
    end

    it "stops at the first non-numeric segment" do
      expect(described_class.compare_numeric_prefixes(["2", "beta", "1"], ["2", "rc", "2"])).to be_nil
    end
  end

  describe ".all" do
    it "skips untrusted tap casks when trust is enabled", :aggregate_failures do
      tap = Tap.fetch("thirdparty", "foo")
      cask_path = write_test_file(tap.cask_dir/"untrusted.rb", <<~RUBY)
        raise "untrusted cask evaluated"
      RUBY

      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return([])
      allow(Tap).to receive(:reject).and_return([tap])
      expect(Cask::CaskLoader).not_to receive(:load).with(cask_path)

      expect { expect(described_class.all).to eq([]) }
        .to output(%r{Skipping thirdparty/foo because it is not trusted}).to_stderr
    ensure
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "allows all casks when trust is disabled" do
      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return([])
      allow(Tap).to receive(:reject).and_return([])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(true)

      expect(described_class.all).to eq([])
    end

    it "skips invalid casks instead of aborting", :aggregate_failures do
      tap = Tap.fetch("thirdparty", "foo")
      write_test_file(tap.cask_dir/"mismatch.rb", <<~RUBY)
        cask "not-mismatch" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/foo.zip"
          name "Foo"
          app "Foo.app"
        end
      RUBY

      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return([])
      allow(Tap).to receive(:reject).and_return([tap])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(true)

      expect { expect(described_class.all).to eq([]) }
        .to output(/Cask 'mismatch' definition is invalid/).to_stderr
    ensure
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "does not load cask source from core cask tokens", :aggregate_failures do
      allow(CoreCaskTap.instance).to receive(:cask_tokens)
        .and_return(['cask "core-source" do HOMEBREW_CACHE.join("evaluated").write("yes") end'])
      allow(Tap).to receive(:reject).and_return([])

      expect { expect(described_class.all).to eq([]) }
        .to output(/Invalid cask token/).to_stderr
    end
  end

  describe ".adoptable", :no_api do
    let(:appdir) { Cask::Config.new.appdir }
    let(:caffeine) { Cask::CaskLoader.load("local-caffeine") }

    before do
      Homebrew::SimulateSystem.os = :sonoma
      stub_const("Homebrew::DEFAULT_PREFIX", HOMEBREW_PREFIX.to_s)
      allow(described_class).to receive(:all).and_return([caffeine])
    end

    it "looks up the installed app name and matches the resolved target" do
      renamed = Cask::CaskLoader.load("with-alt-target")
      write_test_file(appdir/"AnotherName.app/Contents/Info.plist", "plist")
      allow(CoreCaskTap.instance).to receive(:use_api?).and_return(true)
      allow(Homebrew::API::Internal).to receive(:cask_tokens_including).with(["AnotherName.app"])
                                                                       .and_return([renamed.token])
      allow(described_class).to receive(:all).with(core_tokens: [renamed.token]).and_return([renamed])

      expect(described_class.adoptable).to eq([renamed])
    end

    it "skips App Store apps and symlinks before loading casks", :aggregate_failures do
      write_test_file(appdir/"Store.app/Contents/Info.plist", "plist")
      write_test_file(appdir/"Store.app/Contents/_MASReceipt/receipt", "receipt")
      write_test_file(appdir/"Original/Contents/Info.plist", "plist")
      (appdir/"Caffeine.app").make_symlink(appdir/"Original")
      expect(described_class).not_to receive(:all)

      expect(described_class.adoptable).to be_empty
    end

    it "excludes apps managed by another cask" do
      write_test_file(appdir/"Caffeine.app/Contents/Info.plist", "plist")
      allow(Cask::Caskroom).to receive(:casks).and_return([Cask::CaskLoader.load("local-caffeine-clone")])

      expect(described_class.adoptable).to be_empty
    end

    it "excludes apps linked from the default prefix when running in another prefix" do
      prefix = mktmpdir
      stub_const("Homebrew::DEFAULT_PREFIX", prefix.to_s)
      write_test_file(appdir/"Caffeine.app/Contents/Info.plist", "plist")
      (prefix/"Caskroom/local-caffeine/1.2.3").mkpath
      (prefix/"Caskroom/local-caffeine/1.2.3/Caffeine.app").make_symlink(appdir/"Caffeine.app")

      expect(described_class.adoptable).to be_empty
    end

    it "skips ambiguous targets and reports the matching casks", :aggregate_failures do
      write_test_file(appdir/"Caffeine.app/Contents/Info.plist", "plist")
      allow(described_class).to receive(:all).and_return([caffeine, Cask::CaskLoader.load("local-caffeine-clone")])

      expect { expect(described_class.adoptable).to be_empty }
        .to output(/Caffeine.app.*local-caffeine, local-caffeine-clone/).to_stderr
    end

    test_each(%w[disabled incompatible installed]) do |state|
      it "excludes #{state} casks" do
        write_test_file(appdir/"Caffeine.app/Contents/Info.plist", "plist")
        allow(caffeine).to receive(:"#{state}?").and_return(true)

        expect(described_class.adoptable).to be_empty
      end
    end

    it "skips casks that would also install a package or another app" do
      write_test_file(appdir/"Caffeine.app/Contents/Info.plist", "plist")
      write_test_file(appdir/"AnotherName.app/Contents/Info.plist", "plist")
      other = Cask::CaskLoader.load("with-alt-target")
      caffeine.artifacts.add(Cask::Artifact::Pkg.new(caffeine, "Extra.pkg"))
      other.artifacts.add(Cask::Artifact::App.new(other, "Extra.app"))
      allow(described_class).to receive(:all).and_return([caffeine, other])

      expect(described_class.adoptable).to be_empty
    end

    it "recognises a helper linked into an app before staging it", :aggregate_failures do
      cask = Cask::CaskLoader.load("with-alt-target")
      cask.artifacts.add(Cask::Artifact::Binary.new(cask, "Caffeine.app/Contents/MacOS/tool"))
      allow(described_class).to receive(:all).and_return([cask])
      plist = write_test_file(appdir/"AnotherName.app/Contents/Info.plist", "plist")
      link = cask.config.binarydir/"tool"
      link.make_relative_symlink(write_test_file(appdir/"AnotherName.app/Contents/MacOS/tool", "executable"))

      expect(described_class.adoptable).to eq([cask])

      link.unlink
      link.make_relative_symlink(plist)
      expect(described_class.adoptable).to be_empty
    end

    it "skips apps with conflicting helper binaries unless linking is disabled", :aggregate_failures do
      cask = Cask::CaskLoader.load("with-embedded-binary")
      allow(described_class).to receive(:all).and_return([cask])
      write_test_file(appdir/"App.app/Contents/Info.plist", "plist")
      write_test_file(cask.config.binarydir/"binary", "other executable")

      expect(described_class.adoptable).to be_empty

      ENV["HOMEBREW_CASK_OPTS"] = "--no-binaries"
      expect(described_class.adoptable).to eq([cask])
    end
  end

  describe "#any_version_installed?" do
    it "matches #installed?" do
      allow(cask).to receive(:installed?).and_return(true)

      expect(cask.any_version_installed?).to be true
    end
  end

  context "when another tap's cask is installed under an old token", :no_api do
    let(:tap) { Tap.fetch("user/apps") }
    let(:cask) { described_class.new("helper-new", tap:) }

    before do
      write_test_file(tap.path/"cask_renames.json",
                      JSON.generate("helper-old" => "helper-new", "helper-older" => "helper-new"))
      tap.clear_cache
      stub_install("helper-old", Tap.fetch("other/apps"))
    end

    after { FileUtils.rm_rf tap.path.parent }

    def stub_install(token, tap)
      InstallHelper.stub_cask_installation(described_class.new(token, tap:, source: "stub") { version "1.0" })
    end

    it "is not installed but names the other cask" do
      expect([cask.installed?, cask.installed_version, cask.installed_name_from_other_tap])
        .to eq([false, nil, "other/apps/helper-old"])
    end

    it "prefers its own cask installed under another old token" do
      stub_install("helper-older", tap)

      expect([cask.installed?(from_tap: true), cask.installed_version(from_tap: true),
              cask.installed_name_from_other_tap]).to eq([true, "1.0", nil])
    end
  end

  context "when multiple versions are installed" do
    describe "#installed_version" do
      it "uses the last unique version when there are duplicate versions" do
        Dir.mktmpdir do |dir|
          allow(Cask::Caskroom).to receive(:path).and_return(Pathname(dir))
          [
            ["1.2.2", "0999"],
            ["1.2.3", "1000"],
            ["1.2.2", "1001"],
          ].each do |version, timestamp|
            casks_dir = Pathname(dir)/"versioned-cask/.metadata/#{version}/#{timestamp}/Casks"
            casks_dir.mkpath
            # Installed caskfile must exist to count as installed.
            (casks_dir/"versioned-cask.rb").write("cask \"versioned-cask\"\n")
          end

          expect(cask.installed_version).to eq("1.2.2")
        end
      end
    end
  end

  describe "#pinned?" do
    it "ignores and replaces a dangling pin", :aggregate_failures do
      HOMEBREW_PINNED_CASKS.mkpath
      cask.pin_path.make_relative_symlink(cask.caskroom_path/"missing")

      expect(cask).not_to be_pinned
      expect(cask.pinned_version).to be_nil

      allow(cask).to receive(:installed_version).and_return("1.0")
      (cask.caskroom_path/"1.0").mkpath
      cask.pin

      expect(cask).to be_pinned
      expect(cask.pinned_version).to eq("1.0")
    end

    it "replaces a regular file pin record" do
      HOMEBREW_PINNED_CASKS.mkpath
      cask.pin_path.write("not a symlink")
      allow(cask).to receive(:installed_version).and_return("1.0")
      (cask.caskroom_path/"1.0").mkpath

      cask.pin

      expect(cask).to be_pinned.and have_attributes(pin_path: be_a_symlink)
    end
  end

  describe "load" do
    let(:tap_path) { CoreCaskTap.instance.path }
    let(:file_dirname) { Pathname.new(__FILE__).dirname }
    let(:relative_tap_path) { tap_path.relative_path_from(file_dirname) }

    it "returns an instance of the Cask for the given token" do
      c = Cask::CaskLoader.load("local-caffeine")
      expect(c).to be_a(described_class).and have_attributes(token: "local-caffeine")
    end

    it "returns an instance of the Cask from a specific file location", :aggregate_failures do
      c = Cask::CaskLoader.from_path("#{tap_path}/Casks/local-caffeine.rb")
      expect(c).to be_a(described_class)
      expect(c).not_to be_loaded_from_api
      expect(c).not_to be_loaded_from_internal_api
      expect(c.token).to eq("local-caffeine")
    end

    it "returns an instance of the Cask from a JSON file", :aggregate_failures do
      c = Cask::CaskLoader.from_path("#{TEST_FIXTURE_DIR}/cask/caffeine.json")
      expect(c).to be_a(described_class)
      expect(c).to be_loaded_from_api
      expect(c).not_to be_loaded_from_internal_api
      expect(c.token).to eq("caffeine")
    end

    it "returns an instance of the Cask from an internal JSON file", :aggregate_failures do
      c = Cask::CaskLoader.from_path("#{TEST_FIXTURE_DIR}/cask/caffeine.internal.json")
      expect(c).to be_a(described_class)
      expect(c).to be_loaded_from_api
      expect(c).to be_loaded_from_internal_api
      expect(c.token).to eq("caffeine")
    end

    it "rejects loading a file URL" do
      expect { Cask::CaskLoader.load("file://#{tap_path}/Casks/local-caffeine.rb") }
        .to raise_error(Cask::CaskUnavailableError)
    end

    it "rejects missing file URLs without downloading" do
      expect do
        Cask::CaskLoader.load("file://#{tap_path}/Casks/notacask.rb")
      end.to raise_error(Cask::CaskUnavailableError)
    end

    it "returns an instance of the Cask from a relative file location" do
      c = Cask::CaskLoader.from_path(relative_tap_path/"Casks/local-caffeine.rb")
      expect(c).to be_a(described_class).and have_attributes(token: "local-caffeine")
    end

    it "uses exact match when loading by token" do
      expect([Cask::CaskLoader.load("test-opera").token, Cask::CaskLoader.load("test-opera-mail").token])
        .to eq(["test-opera", "test-opera-mail"])
    end

    it "raises an error when attempting to load a Cask that doesn't exist" do
      expect do
        Cask::CaskLoader.load("notacask")
      end.to raise_error(Cask::CaskUnavailableError)
    end
  end

  describe "#timestamped_versions" do
    it "lists the versions with metadata ordered by timestamp" do
      caskroom_path = mktmpdir
      (caskroom_path/".metadata/2.0/20240101000000.000").mkpath
      (caskroom_path/".metadata/1.0/20250101000000.000").mkpath

      expect(cask.timestamped_versions(caskroom_path:))
        .to eq([["2.0", "20240101000000.000"], ["1.0", "20250101000000.000"]])
    end
  end

  describe "#font?" do
    it "is true only when every artifact is a font", :aggregate_failures do
      font_and_app = described_class.new("font-and-app") do
        font "Font.ttf"
        app "App.app"
      end

      expect(described_class.new("font-only") { font "Font.ttf" }.font?).to be true
      expect(font_and_app.font?).to be false
    end
  end

  describe "#reloadable_ref" do
    it "is the full name for a cask loaded from the API" do
      expect(described_class.new("api-cask", loaded_from_api: true).reloadable_ref).to eq("api-cask")
    end

    it "is the source file for a cask loaded from a file" do
      path = cask_path("local-caffeine")

      expect(Cask::CaskLoader.from_path(path).reloadable_ref).to eq(path)
    end

    it "raises when the cask has no source file" do
      expect { cask.reloadable_ref }.to raise_error(RuntimeError, "unexpected nil cask sourcefile_path")
    end
  end

  context "when loaded from the internal API" do
    it "cannot be serialised with variations" do
      expect { described_class.new("internal", loaded_from_internal_api: true).to_hash_with_variations }
        .to raise_error(UsageError, /Cannot call #to_hash_with_variations on casks loaded from the internal API/)
    end
  end

  describe "metadata" do
    it "rejects an unknown timestamp symbol" do
      expect { cask.metadata_timestamped_path(timestamp: :yesterday) }
        .to raise_error(Cask::CaskError, "Invalid timestamp symbol :yesterday. Valid symbols are :latest and :now.")
    end

    it "proposes a versioned metadata directory name for each instance" do
      cask_token = "local-caffeine"
      c = Cask::CaskLoader.load(cask_token)
      metadata_timestamped_path = Cask::Caskroom.path.join(cask_token, ".metadata", c.version.to_s)
      expect(c.metadata_versioned_path.to_s).to eq(metadata_timestamped_path.to_s)
    end
  end

  describe "outdated" do
    it "ignores the Casks that have auto_updates true (without --greedy)", :aggregate_failures do
      c = Cask::CaskLoader.load("auto-updates")
      expect(c).not_to be_outdated
      expect(c.outdated_version).to be_nil
    end

    it "ignores the Casks that have version :latest (without --greedy)", :aggregate_failures do
      c = Cask::CaskLoader.load("version-latest-string")
      expect(c).not_to be_outdated
      expect(c.outdated_version).to be_nil
    end
  end

  describe "outdated auto-updating versioned casks with bundle metadata" do
    let(:dir) { Pathname(mktmpdir) }
    sig { returns(Pathname) }
    let(:cask_file) { dir/"auto-updates-bundle-check.rb" }
    sig { returns(T::Array[String]) }
    let(:artifacts) { ['app "MyFancyApp.app"'] }

    before do
      InstallHelper.stub_cask_installation(write_auto_updates_cask(cask_file, version: "2.57", artifacts:))
      allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(true)
    end

    it "is outdated when the installed short version is lower than the tap version" do
      tap_version = "2.61"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.57", bundle_version: "2057")

      expect(cask.outdated_version).to eq("2.57")
    end

    context "when auto-update upgrades are disabled" do
      before { allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(false) }

      it "is not outdated" do
        tap_version = "2.61"
        cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
        allow(cask).to receive(:installed_version).and_return("2.57")
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.57", bundle_version: "2057")

        expect(cask.outdated_version).to be_nil
      end
    end

    it "is not outdated when the bundle version of the installed app cannot be read" do
      cask = write_auto_updates_cask(cask_file, version: "2.61", artifacts:)
      write_test_file(cask.config.appdir/"MyFancyApp.app/Contents/Info.plist", "")
      allow(Homebrew::BundleVersion).to receive(:from_info_plist)
        .and_raise(ErrorDuringExecution.new(["plutil"], status: 1))

      expect(cask.outdated_version).to be_nil
    end

    it "is outdated when the short version matches but the installed build is older" do
      cask = write_auto_updates_cask(cask_file, version: "2.61,3000", artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2061")

      expect(cask.outdated_version).to eq("2.57")
    end

    it "uses the recorded app target when the current cask renames the app" do
      cask = write_auto_updates_cask(cask_file, version: "2.61", artifacts: ['app "App.app", target: "New.app"'])
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.60")
      stub_cask_bundle_version(cask.config.appdir/"New.app", short_version: "3.0")

      expect(cask.outdated_version).to eq("2.57")
    end

    it "is not outdated when the short version matches and the bundle version matches any CSV candidate" do
      tap_version = "2.61,3000,2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the installed short version is higher than the tap version" do
      tap_version = "2.61"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.62", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when kilohearts-installer 2.4.6 is installed and its app reports 1.1.69" do
      cask = write_auto_updates_cask(dir/"kilohearts-installer.rb", version: "2.4.6", token: "kilohearts-installer",
                                     artifacts: ['app "Kilohearts Installer.app"'])
      InstallHelper.stub_cask_installation(cask)
      stub_cask_bundle_version(cask.config.appdir/"Kilohearts Installer.app",
                               short_version: "1.1.69", bundle_version: "1.1.69")

      expect(cask.outdated?).to be(false)
    end

    test_each([
      ["2026.3.0.2,263.7307.351", "2026.3.0.2", "PY-263.7307.351", false],
      ["90.0-82050,vHbjDs9q4X", "17.2.5", "90.0.82050", false],
      ["8.8.0,7044145585217083655,540056698", "8.8.0", "014320", false],
    ]) do |version, short_version, bundle_version, outdated|
      it "checks the current receipt #{version} against app version #{short_version} and build #{bundle_version}" do
        cask = write_auto_updates_cask(cask_file, version:, artifacts:)
        allow(cask).to receive(:installed_version).and_return(version)
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:, bundle_version:)

        expect(cask.outdated?).to be(outdated)
      end
    end

    test_each([
      ["PS-263.7307.351", true],
      ["PS-263.7307.352", false],
      ["PS-263.7307.353", false],
    ]) do |bundle_version, outdated|
      it "compares the product-prefixed build #{bundle_version} with the cask build" do
        cask = write_auto_updates_cask(cask_file, version: "2026.3.0.1,263.7307.352", artifacts:)
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2026.3.0.1", bundle_version:)

        expect(cask.outdated?).to be(outdated)
      end
    end

    it "is not outdated when the installed short version directly matches the tap version" do
      tap_version = "2.61"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the installed bundle version directly matches the tap version" do
      tap_version = "2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the installed short and bundle versions combine to the tap version" do
      tap_version = "2.61-2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57-2056")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the tap version has a suffix absent from the app bundle" do
      tap_version = "3.6.4-28955b81"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("3.6.3-931da4a1")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "3.6.4", bundle_version: "3.6.4")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the combined installed version is higher than the tap version" do
      tap_version = "2.61-2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57-2056")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2058")

      expect(cask.outdated_version).to be_nil
    end

    it "is outdated when the combined installed version is lower than the tap version" do
      tap_version = "2.61-2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57-2056")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2056")

      expect(cask.outdated_version).to eq("2.57-2056")
    end

    it "is not outdated when the installed short version matches a CSV build candidate" do
      tap_version = "2.61,2057"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2057", bundle_version: "3000")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the short version matches and the bundle version is higher than all CSV candidates" do
      tap_version = "2.61,2056,2055"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    context "with a CSV version list" do
      let(:test_cask) do
        tap_version = "2.61,3000,2057"
        write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      end

      it "matches a bundle version after the first candidate", :aggregate_failures do
        allow(test_cask).to receive(:installed_version).and_return("2.57")
        stub_cask_bundle_version(test_cask.config.appdir/"MyFancyApp.app", short_version:  "2.61",
                                                                           bundle_version: "2057")

        expect(test_cask.version.csv.first).not_to eq("2057")
        expect(test_cask.outdated_version).to be_nil
      end
    end

    it "is not outdated when the app bundle metadata cannot be read" do
      tap_version = "2.61"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")

      expect(cask.outdated_version).to be_nil
    end

    it "falls back to the bundle version when the short version is missing" do
      tap_version = "2.61,3000"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.57")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", bundle_version: "2057")

      expect(cask.outdated_version).to eq("2.57")
    end

    it "ignores bad bundle versions when the short version is missing" do
      tap_version = "2026.406.0"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2025.816.0")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", bundle_version: "0.0")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the self-updated short version is a prefix of the tap version" do
      cask = write_auto_updates_cask(cask_file, version: "2.4.5", artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.3")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.4", bundle_version: "200")

      expect(cask.outdated_version).to be_nil
    end

    it "is outdated when a self-updated short version is lower than a tap version with fewer segments" do
      cask = write_auto_updates_cask(cask_file, version: "7.3", artifacts:)
      allow(cask).to receive(:installed_version).and_return("7.1.4")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "7.2.1", bundle_version: "7224")

      expect(cask.outdated_version).to eq("7.1.4")
    end

    it "compares a single-number tap version with the build when the short version looks newer" do
      cask = write_auto_updates_cask(cask_file, version: "820", artifacts:)
      allow(cask).to receive(:installed_version).and_return("800")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "2026.5.1",
                                                                    bundle_version: "810")

      expect(cask.outdated_version).to eq("800")
    end

    it "skips an older dotted build even when the shared short version segments suggest an upgrade" do
      cask = write_auto_updates_cask(cask_file, version: "2026.4", artifacts:)
      allow(cask).to receive(:installed_version).and_return("2026.3")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "7.2.1",
                                                                    bundle_version: "2026.5")

      expect(cask.outdated_version).to be_nil
    end

    it "is outdated when the unchanged short version is lower than a tap version with more segments" do
      tap_version = "158.0.1"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("158.0")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "158.0",
                                                                    bundle_version: "15826.10.13")

      expect(cask.outdated_version).to eq("158.0")
    end

    it "is outdated when the unchanged short version is lower than a tap version with fewer segments" do
      tap_version = "157.0"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("156.0.1")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "156.0.1",
                                                                    bundle_version: "15626.9.20")

      expect(cask.outdated_version).to eq("156.0.1")
    end

    it "is not outdated when a self-updated short version is higher than a tap version with more segments" do
      cask = write_auto_updates_cask(cask_file, version: "158.0.1", artifacts:)
      allow(cask).to receive(:installed_version).and_return("158.0")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "159.0",
                                                                    bundle_version: "42.1.0")

      expect(cask.outdated_version).to be_nil
    end

    it "is not outdated when the unchanged short version has a bundle version matching a CSV tap version" do
      tap_version = "1.0.1,3000"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("1.0")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "1.0", bundle_version: "3000")

      expect(cask.outdated_version).to be_nil
    end

    it "skips a tap version older than the unchanged short version" do
      tap_version = "158.0"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("158.0.1")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "158.0.1",
                                                                    bundle_version: "15826.10.20")

      expect(cask.outdated_version).to be_nil
    end

    it "is outdated when the unchanged short and bundle versions match a CSV installation record" do
      tap_version = "2.61,2058"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.61,2057")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to eq("2.61,2057")
    end

    test_each([
      ["3.0,9809", "3.0.1,9900", true],
      ["3.0.1,9900", "3.0,9809", false],
      ["3.0,9809", "3.0.0,9900", true],
      ["3.0,9809", "3.0.0,9900,9809", false],
    ]) do |installed, tap, outdated|
      it "compares the short versions before the builds for #{installed} and #{tap}" do
        cask = write_auto_updates_cask(cask_file, version: tap, artifacts:)
        allow(cask).to receive(:installed_version).and_return(installed)
        short_version, bundle_version = installed.split(",")
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:, bundle_version:)

        expect(cask.outdated?(greedy: true)).to be(outdated)
      end
    end

    it "refreshes the receipt when a self-update adds a short version component" do
      cask = write_auto_updates_cask(cask_file, version: "3.0.1,9900", artifacts:)
      allow(cask).to receive(:installed_version).and_return("3.0,9809")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "3.0.1", bundle_version: "9900")

      expect { |block| cask.outdated_version(greedy: true, &block) }.to yield_control
    end

    test_each([
      ["2.61,2058", "2.61,2057.0"],
      ["2.61,2058,2057.0", nil],
      ["2.61,2058,2056.0", nil],
    ]) do |tap, expected|
      it "compares the recorded build 2057.0 with the builds in #{tap}" do
        cask = write_auto_updates_cask(cask_file, version: tap, artifacts:)
        allow(cask).to receive(:installed_version).and_return("2.61,2057.0")
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "2.61",
                                                                      bundle_version: "2057.0")

        expect(cask.outdated_version).to eq(expected)
      end
    end

    it "skips a tap build rollback when the app still matches the CSV installation record" do
      cask = write_auto_updates_cask(cask_file, version: "2.61,2056", artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.61,2057")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to be_nil
    end

    test_each(["2.61,PS-2057.0", "2.61,2057.0"]) do |recorded_version|
      it "recognises the installed build PS-2057.0 recorded as #{recorded_version}" do
        cask = write_auto_updates_cask(cask_file, version: "2.61,2058", artifacts:)
        allow(cask).to receive(:installed_version).and_return(recorded_version)
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:  "2.61",
                                                                      bundle_version: "PS-2057.0")

        expect(cask.outdated_version).to eq(recorded_version)
      end
    end

    it "is outdated when the app has updated past the recorded build but is still behind the tap" do
      tap_version = "2.61,2058"
      cask = write_auto_updates_cask(cask_file, version: tap_version, artifacts:)
      allow(cask).to receive(:installed_version).and_return("2.61,2056")
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2057")

      expect(cask.outdated_version).to eq("2.61,2056")
    end

    # Brave reports 158.1.100.59 for its cask version 1.100.59.0,200.59.
    test_each([
      ["158.1.100.59", "200.59", "1.100.59.0,200.59"],
      ["158.1.100.65", "200.65", nil],
    ]) do |short_version, bundle_version, expected|
      it "compares the recorded version when the app installed as 158.1.100.59 reports #{short_version}" do
        cask = write_auto_updates_cask(cask_file, version: "1.100.62.0,200.62", artifacts:)
        allow(cask).to receive_messages(
          installed_version: "1.100.59.0,200.59",
          tab:               Cask::Tab.new(source: { "bundle_short_version" => "158.1.100.59",
                                                     "bundle_version"       => "200.59" }),
        )
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version:, bundle_version:)

        expect(cask.outdated_version).to eq(expected)
      end
    end
  end

  describe "outdated versioned casks" do
    shared_examples "versioned casks" do |tap_version, installed_version, expected_output|
      let(:cask) { described_class.new("basic-cask") }

      context "when version #{installed_version.inspect} is installed and the tap version is #{tap_version}" do
        it "returns #{expected_output.inspect} as the outdated version" do
          allow(cask).to receive_messages(installed_version:,
                                          version:           Cask::DSL::Version.new(tap_version))
          expect(cask.outdated_version).to eq expected_output
        end
      end
    end

    describe "installed version is equal to tap version => not outdated" do
      include_examples "versioned casks", "1.2.3", "1.2.3", nil
    end

    describe "installed version is different than tap version => outdated" do
      include_examples "versioned casks", "1.2.4", "1.2.3", "1.2.3"
      include_examples "versioned casks", "1.2.4", "1.2.4", nil
    end
  end

  describe "outdated :latest casks" do
    shared_examples ":latest cask" do |greedy, outdated_sha, tap_version, installed_version, expected_output|
      let(:cask) { described_class.new("basic-cask") }

      context "when versions #{installed_version} are installed and the " \
              "tap version is #{tap_version}, greedy is #{greedy} and outdated_sha is #{outdated_sha}" do
        it "returns #{expected_output.inspect} as the outdated version" do
          allow(cask).to receive_messages(installed_version:,
                                          version:                Cask::DSL::Version.new(tap_version),
                                          outdated_download_sha?: outdated_sha)
          expect(cask.outdated_version(greedy:)).to eq expected_output
        end
      end
    end

    describe ":latest version installed, :latest version in tap" do
      include_examples ":latest cask", false, false, "latest", "latest", nil
      include_examples ":latest cask", true, false, "latest", "latest", nil
      include_examples ":latest cask", true, true, "latest", "latest", "latest"
    end

    describe "numbered version installed, :latest version in tap" do
      include_examples ":latest cask", false, false, "latest", "1.2.3", nil
      include_examples ":latest cask", true, false, "latest", "1.2.3", nil
      include_examples ":latest cask", true, true, "latest", "1.2.3", "1.2.3"
    end

    describe "latest version installed, numbered version in tap" do
      include_examples ":latest cask", false, false, "1.2.3", "latest", "latest"
      include_examples ":latest cask", true, false, "1.2.3", "latest", "latest"
      include_examples ":latest cask", true, true, "1.2.3", "latest", "latest"
    end
  end

  describe "full_name" do
    context "when it is a core cask" do
      it "is the cask token" do
        c = Cask::CaskLoader.load("local-caffeine")
        expect(c.full_name).to eq("local-caffeine")
      end
    end

    context "when it is from a non-core tap" do
      it "returns the fully-qualified name of the cask" do
        allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(true)
        c = Cask::CaskLoader.load("third-party/tap/third-party-cask")
        expect(c.full_name).to eq("third-party/tap/third-party-cask")
      end
    end

    context "when it is from no known tap" do
      it "returns the cask token" do
        path = mktmpdir/"tapless-cask.rb"
        path.write "cask 'tapless-cask'"

        expect(Cask::CaskLoader.from_path(path).full_name).to eq("tapless-cask")
      end
    end
  end

  describe "#artifacts_list" do
    subject(:cask) { Cask::CaskLoader.load("many-artifacts") }

    before do
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false
    end

    it "returns all artifacts when no options are given" do
      expected_artifacts = [
        { uninstall_preflight: nil },
        { preflight: nil },
        { uninstall: [{
          rmdir: "#{TEST_TMPDIR}/empty_directory_path",
          trash: ["#{TEST_TMPDIR}/bar", "#{TEST_TMPDIR}/foo"],
        }] },
        { pkg: ["ManyArtifacts/ManyArtifacts.pkg"] },
        { app: ["ManyArtifacts/ManyArtifacts.app"], target: "#{TEST_TMPDIR}/cask-appdir/ManyArtifacts.app" },
        { uninstall_postflight: nil },
        { postflight: nil },
        { zap: [{
          rmdir: ["~/Library/Application Support/ManyArtifacts", "~/Library/Caches/ManyArtifacts"],
          trash: "~/Library/Logs/ManyArtifacts.log",
        }] },
      ]

      expect(cask.artifacts_list).to match_array(expected_artifacts)
    end

    it "returns only uninstall artifacts when uninstall_only is true" do
      expected_artifacts = [
        { uninstall_preflight: nil },
        { uninstall: [{
          rmdir: "#{TEST_TMPDIR}/empty_directory_path",
          trash: ["#{TEST_TMPDIR}/bar", "#{TEST_TMPDIR}/foo"],
        }] },
        { app: ["ManyArtifacts/ManyArtifacts.app"] },
        { uninstall_postflight: nil },
        { zap: [{
          rmdir: ["~/Library/Application Support/ManyArtifacts", "~/Library/Caches/ManyArtifacts"],
          trash: "~/Library/Logs/ManyArtifacts.log",
        }] },
      ]

      expect(cask.artifacts_list(uninstall_only: true)).to eq(expected_artifacts)
    end
  end

  describe "#rename_list" do
    subject(:cask) { Cask::CaskLoader.load("many-renames") }

    it "returns the correct rename list" do
      expect(cask.rename_list).to eq([
        { from: "Foobar.app", to: "Foo.app" },
        { from: "Foo.app", to: "Bar.app" },
      ])
    end
  end

  describe "#uninstall_flight_blocks?" do
    before do
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false
    end

    matcher :have_uninstall_flight_blocks do
      match do |actual|
        actual.uninstall_flight_blocks? == true
      end
    end

    it "returns true when there are uninstall flight blocks" do
      cask = Cask::CaskLoader.load("many-artifacts")
      expect(cask).to have_uninstall_flight_blocks
    end

    it "returns false when there are no flight blocks" do
      cask = Cask::CaskLoader.load("local-caffeine")
      expect(cask).not_to have_uninstall_flight_blocks
    end
  end

  describe "#supports_linux?" do
    test_each([
      ["with-depends-on-macos-bare", false],
      ["with-depends-on-maximum-macos", false],
      ["with-depends-on-macos-in-on-macos", true],
      ["with-depends-on-linux-bare", true],
      ["with-non-executable-binary", true],
      ["basic-cask", true],
      ["with-installer-manual", true],
    ]) do |token, supported|
      it "returns #{supported} for #{token}" do
        expect(Cask::CaskLoader.load(token).supports_linux?).to be(supported)
      end
    end
  end

  describe "#supports_macos?" do
    it "returns false for casks with bare depends_on :linux" do
      expect(Cask::CaskLoader.load("with-depends-on-linux-bare").supports_macos?).to be false
    end

    it "returns false on ARM for casks with depends_on :linux inside on_arm" do
      allow(Hardware::CPU).to receive(:type).and_return(:arm)
      cask = described_class.new("example") { on_arm { depends_on :linux } }

      expect(cask.supports_macos?).to be false
    end
  end

  describe "#incompatible?" do
    let(:cask) do
      described_class.new("example") do
        version "1.2.3"
        sha256 :no_check
        url "https://brew.sh/example.zip"
        depends_on macos: :sonoma
        depends_on arch: :arm64
        app "Example.app"
      end
    end

    test_each([[:sonoma, :arm, false], [:ventura, :arm, true], [:sonoma, :intel, true],
               [:linux, :arm, true]]) do |(os, arch, incompatible)|
      it "is #{incompatible} on #{os} #{arch}" do
        Homebrew::SimulateSystem.with(os:, arch:) do
          expect(cask.incompatible?).to be(incompatible)
        end
      end
    end

    it "reads the value stored in the internal API" do
      cask = described_class.new("example", loaded_from_api: true, loaded_from_internal_api: true,
                                            api_source: { "incompatible" => true })

      expect(cask.incompatible?).to be(true)
    end
  end

  describe "#outdated_info" do
    it "includes pinned cask details", :aggregate_failures do
      cask = Cask::CaskLoader.load("local-caffeine")
      allow(cask).to receive_messages(outdated_version: "1.2.2", pinned?: true, pinned_version: "1.2.2")

      expect(cask.outdated_info(false, true, false, false, false))
        .to eq("local-caffeine (1.2.2) != 1.2.3 [pinned at 1.2.2]")
      expect(cask.outdated_info(false, false, true, false, false)).to include(
        pinned:         true,
        pinned_version: "1.2.2",
      )
    end
  end

  describe "#to_h" do
    let(:expected_json) do
      (TEST_FIXTURE_DIR/"cask/everything.json").read.strip.gsub("$APPDIR", "#{TEST_TMPDIR}/cask-appdir")
    end

    context "when loaded from cask file" do
      it "returns expected hash", :aggregate_failures do
        Homebrew::SimulateSystem.os = :sonoma

        cask = Cask::CaskLoader.load("everything")

        expect(cask.tap).to receive(:git_head).and_return("abcdef1234567890abcdef1234567890abcdef12")

        hash = cask.to_h

        expect(hash).to be_a(Hash)
        expect(JSON.pretty_generate(hash)).to eq(expected_json)
      end
    end

    context "when loaded from json file" do
      it "returns expected hash" do
        hash = Cask::CaskLoader::FromAPILoader.new(
          "everything", from_json: JSON.parse(expected_json)
        ).load(config: nil).to_h

        expect([hash, JSON.pretty_generate(hash)]).to match([be_a(Hash), eq(expected_json)])
      end
    end
  end

  describe "#refresh_copy" do
    it "does not carry cached languages or downloads into another platform" do
      original = Homebrew::SimulateSystem.with(os: :macos, arch: :arm) do
        described_class.new("platform-languages") do
          on_arm { language("en", default: true) { "en" } }
          on_intel { language("fr", default: true) { "fr" } }
        end
      end
      original.languages
      original.download = Pathname("/downloaded/archive.zip")
      copy = Homebrew::SimulateSystem.with(os: :macos, arch: :intel) { original.refresh_copy }

      expect([copy.languages, copy.download, original.languages]).to eq([["fr"], nil, ["en"]])
    end

    it "honours the requested language over the installed configuration" do
      original = Cask::CaskLoader.load("with-many-languages")
      original.config_path.dirname.mkpath
      original.config_path.write(Cask::Config.new(explicit: { languages: ["en"] }).to_json)

      expect(original.refresh_copy(config: Cask::Config.new(explicit: { languages: ["cs"] })).language).to eq("cs")
    end

    context "with an API cask" do
      let(:original) do
        Homebrew::SimulateSystem.with(os: :macos, arch: :arm) do
          Cask::CaskLoader::FromAPILoader.new(
            "sha256-os", from_json: JSON.parse(Cask::CaskLoader.load("sha256-os").to_hash_with_variations.to_json)
          ).load(config: nil)
        end
      end

      it "reloads the cask to select the simulated platform's values" do
        expect(Homebrew::SimulateSystem.with(os: :linux, arch: :intel) { original.refresh_copy.url.to_s })
          .to include("caffeine-intel-linux")
      end
    end
  end

  describe "#refresh_copy when loaded from installed JSON" do
    let(:caskfile) do
      (Cask::Caskroom.path/"removed-cask/.metadata/1.0/20250101000000.000/Casks").tap(&:mkpath)/"removed-cask.json"
    end

    before { caskfile.write("{}") }

    it "reloads removed casks from their recorded installed path" do
      original = Cask::CaskLoader.load_from_installed_caskfile(caskfile, api_fallback: false)
      caskfile.write({ version: "2.0", artifacts: [{ app: ["Removed.app"] }] }.to_json)
      copy = original.refresh_copy

      expect([copy.version.to_s, copy.sourcefile_path, copy.loaded_from_metadata?]).to eq(["2.0", caskfile, true])
    end

    it "preserves disabled API fallback" do
      original = Cask::CaskLoader.load_from_installed_caskfile(caskfile, api_fallback: false)
      expect(Homebrew::API).not_to receive(:cask_token?)

      original.refresh_copy
    end

    context "with missing artifacts" do
      before do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("removed-cask").and_return(nil)
      end

      it "preserves enabled API fallback" do
        original = Cask::CaskLoader.load_from_installed_caskfile(caskfile)
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("removed-cask").and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: described_class.new("removed-cask") {
            app "Removed.app"
          }),
        )

        expect(original.refresh_copy.artifacts_list(uninstall_only: true)).to eq([{ app: ["Removed.app"] }])
      end
    end
  end

  describe "#refresh_for_tag" do
    let(:cask) { Cask::CaskLoader.load("on-linux-asymmetric") }

    let(:invalid_on_linux_cask) do
      Homebrew::SimulateSystem.with(os: :macos) do
        described_class.new("on-linux-invalid") do
          on_macos { version "1.2.3" }
          sha256 :no_check
          major_minor = version&.major_minor || raise(Cask::CaskInvalidError.new(cask, "version is macOS-only"))
          url "https://brew.sh/foo-#{major_minor}.zip"
        end
      end
    end

    it "yields with the cask refreshed for a supported tag" do
      tag = Utils::Bottles::Tag.new(system: :sonoma, arch: :intel)
      expect(cask.refresh_for_tag(tag) { cask.url.to_s }).to include("caffeine-intel-darwin")
    end

    it "yields for a Linux architecture whose checksum is missing" do
      tag = Utils::Bottles::Tag.new(system: :linux, arch: :arm)
      expect(cask.refresh_for_tag(tag) { cask.url.to_s }).to include("caffeine-arm-linux")
    end

    it "returns nil for a tag the cask cannot be refreshed for" do
      tag = Utils::Bottles::Tag.new(system: :linux, arch: :arm)
      expect(invalid_on_linux_cask.refresh_for_tag(tag) { invalid_on_linux_cask.url }).to be_nil
    end
  end

  describe "#to_hash_with_variations" do
    let(:expected_versions_variations) do
      <<~JSON
        {
          "golden_gate": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "tahoe": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "sequoia": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "sonoma": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "ventura": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "monterey": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.3/intel.zip"
          },
          "big_sur": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin/1.2.0/intel.zip",
            "version": "1.2.0",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "arm64_big_sur": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin-arm64/1.2.0/arm.zip",
            "version": "1.2.0",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "x86_64_linux": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin//intel.zip",
            "version": null,
            "sha256": null
          },
          "arm64_linux": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine/darwin-arm64//arm.zip",
            "version": null,
            "sha256": null
          }
        }
      JSON
    end
    let(:expected_sha256_variations) do
      <<~JSON
        {
          "golden_gate": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "tahoe": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "sequoia": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "sonoma": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "ventura": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "monterey": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "big_sur": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "x86_64_linux": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel.zip",
            "sha256": null
          },
          "arm64_linux": {
            "sha256": null
          }
        }
      JSON
    end
    let(:expected_sha256_variations_os) do
      <<~JSON
        {
          "golden_gate": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "tahoe": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "sequoia": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "sonoma": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "ventura": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "monterey": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "big_sur": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-darwin.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "x86_64_linux": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-intel-linux.zip",
            "sha256": "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"
          },
          "arm64_linux": {
            "url": "file://#{TEST_FIXTURE_DIR}/cask/caffeine-arm-linux.zip"
          }
        }
      JSON
    end

    around do |example|
      Homebrew::SimulateSystem.with(os: :monterey, arch: :arm) { example.run }
    end

    it "returns language variations with a deterministic default" do
      hash = JSON.parse(JSON.generate(Cask::CaskLoader.load("with-languages").to_hash_with_variations))

      expect(hash.slice("url", "sha256", "language_variations")).to eq({
        "url"                 => "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip",
        "sha256"              => "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94",
        "language_variations" => [
          {
            "languages" => ["zh"],
            "default"   => false,
            "value"     => "zh-CN",
            "url"       => "file://#{TEST_FIXTURE_DIR}/cask/container.tar.gz",
            "sha256"    => "fab685fabf73d5a9382581ce8698fce9408f5feaa49fa10d9bc6c510493300f5",
            "artifacts" => [{
              "app"    => ["Container.app"],
              "target" => "#{TEST_TMPDIR}/cask-appdir/Container.app",
            }],
          },
          { "languages" => ["en-US"], "default" => true, "value" => "en-US" },
        ],
      })
    end

    it "preserves the cask configuration while generating language variations" do
      appdir = Pathname(TEST_TMPDIR)/"configured-appdir"
      config = Cask::Config.from_json({ default: { appdir:, languages: ["en-US"] } }.to_json)
      hash = Cask::CaskLoader.load("with-languages", config:).to_hash_with_variations

      expect([
        hash.dig("artifacts", 0, :target),
        hash.dig("language_variations", 0, "artifacts", 0, :target),
      ]).to eq([appdir/"Caffeine.app", appdir/"Container.app"].map(&:to_s))
    end

    it "returns the correct variations hash for a cask with multiple versions" do
      c = Cask::CaskLoader.load("multiple-versions")
      h = c.to_hash_with_variations

      expect([h,
              JSON.pretty_generate(h["variations"])]).to match([be_a(Hash), eq(expected_versions_variations.strip)])
    end

    it "returns the correct variations hash for a cask different sha256s on each arch" do
      c = Cask::CaskLoader.load("sha256-arch")
      h = c.to_hash_with_variations

      expect([h, JSON.pretty_generate(h["variations"])]).to match([be_a(Hash), eq(expected_sha256_variations.strip)])
    end

    it "returns the correct variations hash for a cask different sha256s on each arch and os" do
      c = Cask::CaskLoader.load("sha256-os")
      h = c.to_hash_with_variations

      expect([h,
              JSON.pretty_generate(h["variations"])]).to match([be_a(Hash), eq(expected_sha256_variations_os.strip)])
    end

    it "emits variations without checksums for Linux architectures a cask omits" do
      c = Cask::CaskLoader.load("on-linux-asymmetric")
      h = JSON.parse(JSON.generate(c.to_hash_with_variations))

      expect(h["variations"]["arm64_linux"]).to include(
        "depends_on" => { "arch" => [{ "type" => "intel", "bits" => 64 }] },
        "sha256"     => nil,
      )
    end

    it "emits Linux variations for a cask with Linux checksums but no `os` stanza" do
      c = Cask::CaskLoader.load("sha256-linux")
      h = c.to_hash_with_variations

      expect(h["variations"]).to include(:x86_64_linux, :arm64_linux)
    end

    it "emits Linux variations with checksums for a Linux-only cask" do
      c = Cask::CaskLoader.load("sha256-linux-only")
      h = c.to_hash_with_variations

      expect(h["variations"].slice(:x86_64_linux, :arm64_linux).transform_values { |v| v["sha256"].to_s }).to eq(
        x86_64_linux: "244d413861cecb3707cfbcc5c4346d5367daa827da5ea08fb3f3bc2b6276d239",
        arm64_linux:  "9a1c0967baa46828930ccbbc88668d1b0db07e6edf778800ed4da073c00054f8",
      )
    end

    context "for a cask with `on_linux` content but no `os` stanza" do
      let!(:h) do
        c = Cask::CaskLoader.load("on-linux-blocks")
        JSON.parse(JSON.generate(c.to_hash_with_variations))
      end

      it "emits Linux variations" do
        app_image_artifacts = [{
          "app_image" => ["Caffeine.AppImage"],
          "target"    => "#{TEST_TMPDIR}/cask-appimagedir/Caffeine.AppImage",
        }]
        expect(h["variations"].slice("x86_64_linux", "arm64_linux").transform_values do |v|
          v.slice("sha256", "artifacts")
        end).to eq(
          "x86_64_linux" => {
            "sha256"    => "244d413861cecb3707cfbcc5c4346d5367daa827da5ea08fb3f3bc2b6276d239",
            "artifacts" => app_image_artifacts,
          },
          "arm64_linux"  => {
            "sha256"    => "9a1c0967baa46828930ccbbc88668d1b0db07e6edf778800ed4da073c00054f8",
            "artifacts" => app_image_artifacts,
          },
        )
      end
    end

    def big_sur_cask(token)
      described_class.new(token) do
        if token == "architecture-varying"
          arch arm: "ARM64", intel: "64"
          version "1.2.3"
          sha256 arm: "a" * 64, intel: "b" * 64
          url "https://brew.sh/#{arch}.zip"
        else
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.zip"
        end
        depends_on macos: :big_sur
        app "Foo.app"
      end
    end

    shared_context "when recording supported platforms" do
      let(:platform_tags) do
        [
          Utils::Bottles::Tag.new(system: :sonoma, arch: :intel),
          Utils::Bottles::Tag.new(system: :sonoma, arch: :arm),
          Utils::Bottles::Tag.new(system: :monterey, arch: :intel),
          Utils::Bottles::Tag.new(system: :monterey, arch: :arm),
          Utils::Bottles::Tag.new(system: :big_sur, arch: :intel),
          Utils::Bottles::Tag.new(system: :big_sur, arch: :arm),
          Utils::Bottles::Tag.new(system: :linux, arch: :intel),
          Utils::Bottles::Tag.new(system: :linux, arch: :arm),
        ]
      end

      def macos_platforms = [:sonoma, :arm64_sonoma, :monterey, :arm64_monterey, :big_sur, :arm64_big_sur]

      before do
        stub_const("OnSystem::VALID_OS_ARCH_TAGS", platform_tags)
      end
    end

    context "when recording supported platforms" do
      include_context "when recording supported platforms"

      it "records platforms allowed by scoped macOS requirements" do
        c = Cask::CaskLoader.load("with-depends-on-macos-in-on-macos")

        expect(c.to_hash_with_variations["supported_platforms"]).to eq(
          [:sonoma, :arm64_sonoma, :monterey, :arm64_monterey, :x86_64_linux, :arm64_linux],
        )
      end

      it "excludes platforms without complete download data" do
        c = Cask::CaskLoader.load("multiple-versions")

        expect(c.to_hash_with_variations["supported_platforms"]).to eq(macos_platforms)
      end
    end

    context "when recording supported platforms with architecture requirements" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("architecture-restricted") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          on_linux { depends_on arch: :x86_64 }
          binary "foo"
        end
      end

      it "excludes unsupported platforms" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq([*macos_platforms, :x86_64_linux])
      end
    end

    context "when recording supported platforms with macOS artifacts" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("macos-artifact") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          app "Foo.app"
        end
      end

      it "does not infer macOS support from artifact types" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(platform_tags.map(&:to_sym))
      end
    end

    context "when recording supported platforms with a manual installer" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("manual-installer") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          installer manual: "Foo.app"
        end
      end

      it "does not infer macOS support from the installer" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(platform_tags.map(&:to_sym))
      end
    end

    context "when recording supported platforms with Linux artifacts" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("linux-artifact") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          app_image "Foo.AppImage"
        end
      end

      it "does not infer Linux support from artifact types" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(platform_tags.map(&:to_sym))
      end
    end

    context "when recording supported platforms with a bare macOS dependency" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("macos-only") do
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.zip"
          depends_on :macos
          app "Foo.app"
        end
      end

      it "excludes Linux" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(macos_platforms)
      end
    end

    context "when recording supported platforms with a bare Linux dependency" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("linux-only") do
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.zip"
          depends_on :linux
          app_image "Foo.AppImage"
        end
      end

      it "excludes macOS" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq([:x86_64_linux, :arm64_linux])
      end
    end

    context "when recording supported platforms with a stage-only cask" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("stage-only") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          stage_only true
        end
      end

      it "includes the cask" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(platform_tags.map(&:to_sym))
      end
    end

    context "when recording supported platforms with no installable artifact" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("zap-only") do
          version :latest
          arch arm: "arm64", intel: "x86_64"
          sha256 :no_check
          url "https://brew.sh/#{arch}.zip"
          zap trash: "~/Library/Caches/brew-test"
        end
      end

      it "records no supported platforms" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq([])
      end
    end

    context "when recording supported platforms and a cask has no platform variations" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("no-platform-variations") do
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.zip"
          binary "foo"
        end
      end

      it "records every platform" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq(platform_tags.map(&:to_sym))
      end
    end

    context "when recording supported platforms without variations" do
      include_context "when recording supported platforms"

      let(:test_cask) do
        described_class.new("top-level-platform-requirements") do
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.zip"
          depends_on macos: :monterey
          depends_on arch: :x86_64
          binary "foo"
        end
      end

      it "records top-level platform requirements" do
        expect(test_cask.to_hash_with_variations["supported_platforms"]).to eq([:sonoma, :monterey])
      end
    end

    context "when recording supported platforms with the same macOS requirement" do
      include_context "when recording supported platforms"

      let(:tags) do
        OnSystem::ALL_OS_ARCH_COMBINATIONS.map { |os, arch| Utils::Bottles::Tag.new(system: os, arch:) }
      end

      before { stub_const("OnSystem::VALID_OS_ARCH_TAGS", tags) }

      it "serializes architecture-varying and universal casks" do
        architecture_varying = big_sur_cask("architecture-varying")
        universal = big_sur_cask("universal")
        architecture_varying.to_hash_with_variations
        supported_platforms = Timeout.timeout(5) { universal.to_hash_with_variations["supported_platforms"] }

        expect(supported_platforms).to eq(tags.filter_map { |tag| tag.to_sym if tag.macos? })
      end
    end

    context "when recording supported platforms with different macOS requirements" do
      include_context "when recording supported platforms"

      let(:supported_platforms) do
        [:monterey, :sonoma].map do |minimum_macos|
          c = described_class.new("requires-#{minimum_macos}") do
            version :latest
            sha256 :no_check
            url "https://brew.sh/foo.zip"
            depends_on macos: minimum_macos
            binary "foo"
          end

          c.to_hash_with_variations["supported_platforms"]
        end
      end

      it "isolates comparisons between casks" do
        expect(supported_platforms).to eq(
          [
            [:sonoma, :arm64_sonoma, :monterey, :arm64_monterey],
            [:sonoma, :arm64_sonoma],
          ],
        )
      end
    end

    # NOTE: The calls to `Cask.generating_hash!` and `Cask.generated_hash!`
    #       are not idempotent so they can only be used in one test.
    it "tracks when a hash is being generated", :aggregate_failures do
      described_class.generating_hash!
      expect(described_class).to be_generating_hash
      described_class.generated_hash!
      expect(described_class).not_to be_generating_hash
    end

    context "when generating a hash" do
      before { described_class.generating_hash! }
      after { described_class.generated_hash! }

      it "returns the correct hash placeholders", :aggregate_failures do
        h = Cask::CaskLoader.load("placeholders").to_hash_with_variations
        expect(h).to be_a(Hash)
        expect(h["artifacts"].first[:binary].first).to eq "$APPDIR/some/path"
        expect(h["caveats"]).to eq "$HOMEBREW_PREFIX and /$HOME\n"
      end
    end

    context "when loaded from json file" do
      let(:expected_json) do
        (TEST_FIXTURE_DIR/"cask/everything-with-variations.json").read
          .strip
          .gsub("$APPDIR", "#{TEST_TMPDIR}/cask-appdir")
      end

      it "returns expected hash with variations", :aggregate_failures do
        cask = Cask::CaskLoader::FromAPILoader.new("everything-with-variations", from_json: JSON.parse(expected_json))
                                              .load(config: nil)

        hash = cask.to_hash_with_variations

        expect(cask.loaded_from_api?).to be true
        expect(cask.loaded_from_internal_api?).to be false
        expect(hash).to be_a(Hash)
        expect(JSON.pretty_generate(hash)).to eq(expected_json)
      end
    end

    context "for Linux variations" do
      let(:h) do
        c = Cask::CaskLoader.load("sha256-os")
        c.to_hash_with_variations
      end

      it "does not include the macOS dependency" do
        [:x86_64_linux, :arm64_linux].each do |tag|
          merged = Homebrew::API.merge_variations(h.deep_dup, bottle_tag: Utils::Bottles::Tag.from_symbol(tag))
          expect(merged["depends_on"]).not_to include("macos") if merged["depends_on"].present?
        end
      end
    end
  end
end
