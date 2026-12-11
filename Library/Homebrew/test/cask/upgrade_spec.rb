# typed: true
# frozen_string_literal: true

require "cask/upgrade"

RSpec.describe Cask::Upgrade, :cask do
  def auto_updates_path = Pathname(auto_updates.config.appdir).join("MyFancyApp.app")
  let(:auto_updates) { Cask::CaskLoader.load("auto-updates") }
  let(:local_transmission) { Cask::CaskLoader.load("local-transmission-zip") }
  let(:local_caffeine) { Cask::CaskLoader.load("local-caffeine") }
  let(:args) do
    parser = Homebrew::CLI::Parser.new(Homebrew::Cmd::Brew)
    parser.cask_options
    parser.args
  end

  def local_transmission_path = Pathname(local_transmission.config.appdir).join("Transmission.app")
  def local_caffeine_path = Pathname(local_caffeine.config.appdir).join("Caffeine.app")

  before do
    allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(true)
  end

  describe ".reopen_apps_after_upgrade" do
    subject(:upgrade) do
      Class.new(described_class) do
        T.bind(self, T.class_of(Cask::Upgrade))
        public_class_method :reopen_apps_after_upgrade
      end
    end

    it "reopens apps without inheriting Homebrew's temporary directory" do
      ENV["TMPDIR"] = ENV["HOMEBREW_TEMP"] = "/private/tmp"
      environment = mktmpdir/"reopened-app-environment"
      old_cask = Cask::CaskLoader.from_path(cask_path("with-uninstall-quit"))
      old_cask.artifacts
              .grep(Cask::Artifact::Uninstall)
              .fetch(0)
              .bundle_ids_to_reopen << "my.fancy.package.app"

      allow(upgrade).to receive(:system).with("open", "-b", "my.fancy.package.app", any_args)
                                        .and_wrap_original do |system, *_, **options|
        system.call(RbConfig.ruby, "-e", 'puts ENV.values_at("TMPDIR", "HOMEBREW_TEMP").compact',
                    **options, out: environment.to_s)
      end

      upgrade.reopen_apps_after_upgrade(old_cask, local_caffeine)

      expect(environment.read).to be_empty
    end
  end

  it "warns and excludes casks with no version for the current platform" do
    cask = Homebrew::SimulateSystem.with(os: :linux) do
      Cask::Cask.new("macos-only") do
        on_macos do
          version "1.2.3"
        end
      end
    end

    expect do
      expect(described_class.outdated_casks([cask], args:, force: true, quiet: false)).to be_empty
    end.to output(/Not upgrading macos-only, no version is available for the current platform/).to_stderr
  end

  context "when the app has updated itself" do
    let(:old_cask) { Cask::CaskLoader.from_path(cask_path("outdated/auto-updates")) }

    before do
      [old_cask, auto_updates].each do |cask|
        cask.binary Pathname("bin/fancy")
        cask.pkg "helper.pkg"
      end
      auto_updates.zap trash: "~/Library/Caches/fancy"
      InstallHelper.stub_cask_installation(old_cask)
      (old_cask.staged_path/"bin").mkpath
      (old_cask.staged_path/"bin/fancy").write("installed binary")
      (auto_updates.config.binarydir/"fancy").make_relative_symlink(old_cask.staged_path/"bin/fancy")
      stub_cask_bundle_version(auto_updates_path, short_version: "2.61", bundle_version: "2061")
      allow(Cask::Caskroom).to receive(:casks).and_return([auto_updates])
    end

    it "updates the installed definition, receipt and Caskroom paths without reinstalling" do
      install_time = old_cask.install_time
      receipt = JSON.parse(old_cask.tab.tabfile.read)
      described_class.upgrade_casks!(args:)

      installed = Cask::CaskLoader.load_from_installed_caskfile(auto_updates.installed_caskfile, api_fallback: false)
      expect(installed.artifacts.grep(Cask::Artifact::Zap).map(&:to_args))
        .to eq([[{ trash: "~/Library/Caches/fancy" }]])
      receipt.fetch("source").merge!("version" => "2.61", "path" => auto_updates.sourcefile_path.to_s,
                                     "tap" => auto_updates.tap&.name, "tap_git_head" => auto_updates.tap_git_head)
      receipt["uninstall_artifacts"] = JSON.parse(auto_updates.artifacts_list(uninstall_only: true).to_json)
      expect(JSON.parse(auto_updates.tab.tabfile.read)).to eq(receipt)
      expect(auto_updates.install_time).to eq(install_time)
      expect(auto_updates.installed_version).to eq("2.61")
      expect(old_cask.metadata_versioned_path).not_to exist
      expect(old_cask.staged_path).not_to exist
      expect((auto_updates.config.binarydir/"fancy").realpath).to eq((auto_updates.staged_path/"bin/fancy").realpath)
    end

    it "updates the installed definition when HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set" do
      allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(false)

      expect { described_class.upgrade_casks!(args:) }
        .to change(auto_updates, :installed_version).from("2.57").to("2.61")
    end

    it "records the cask version when the app is newer than the cask" do
      stub_cask_bundle_version(auto_updates_path, short_version: "2.62", bundle_version: "2062")

      expect { described_class.upgrade_casks!(args:) }
        .to change(auto_updates, :installed_version).from("2.57").to("2.61")
    end

    test_each([
      ["tunnelblick", "2.61,2061", "2.61 (build 2061)", "2061"],
      ["instantview", "2.61,R0004", "2.61 R0004", "26.01.23"],
      ["vienna", "2.61", "2.61 :0294d207:", "2061"],
      ["marta", "2.61", "2.61 EAP 1", "2.50"],
      ["wiso-steuer-2022", "2.61-RC1", "2.61", "2061"],
    ]) do |token, tap_version, short_version, bundle_version|
      it "keeps the installed definition for #{token}-like versions #{short_version} and #{tap_version}" do
        allow(auto_updates).to receive(:version).and_return(Cask::DSL::Version.new(tap_version))
        stub_cask_bundle_version(auto_updates_path, short_version:, bundle_version:)

        expect { described_class.upgrade_casks!(args:) }.not_to change(auto_updates, :installed_version)
      end
    end

    it "keeps the installed definition when an install artifact changes" do
      auto_updates.pkg "new.pkg"
      described_class.upgrade_casks!(args:)

      expect(old_cask.installed_version).to eq("2.57")
    end

    it "keeps the installed definition when only the short version matches a multi-part cask version" do
      allow(auto_updates).to receive(:version).and_return(Cask::DSL::Version.new("2.61,3000"))
      stub_cask_bundle_version(auto_updates_path, short_version: "2.61")

      expect { described_class.upgrade_casks!(args:) }.not_to change(auto_updates, :installed_version)
    end

    test_each([
      ["2.61,2061", "PS-2061", "2.61,2061"],
      ["2.61,2061", "PS-2062", "2.57"],
      ["2.61,2060,2061", "PS-2061", "2.57"],
    ]) do |tap_version, bundle_version, expected|
      it "records #{expected} for bundle build #{bundle_version} and tap version #{tap_version}" do
        allow(auto_updates).to receive(:version).and_return(Cask::DSL::Version.new(tap_version))
        stub_cask_bundle_version(auto_updates_path, short_version: "2.61", bundle_version:)
        described_class.upgrade_casks!(args:)

        expect(auto_updates).to have_attributes(installed_version: expected, tab: have_attributes(version: expected))
      end
    end

    test_each(["2.62", "0.0"]) do |app_version|
      it "skips a named cask when the bundle reports #{app_version}" do
        stub_cask_bundle_version(auto_updates_path, short_version: app_version)

        expect(described_class.upgrade_casks!(auto_updates, dry_run: true, args:)).to be(false)
      end
    end

    it "keeps a newer installed caskfile when the bundle matches a tap rollback" do
      allow(auto_updates).to receive(:version).and_return(Cask::DSL::Version.new("2.55"))
      stub_cask_bundle_version(auto_updates_path, short_version: "2.55")

      expect { described_class.upgrade_casks!(args:) }.not_to change(auto_updates, :installed_version)
    end

    it "rechecks the app version after an upgrade preview" do
      described_class.upgrade_casks!(args:, dry_run: true)
      stub_cask_bundle_version(auto_updates_path, short_version: "0.0")

      expect { described_class.upgrade_casks!(args:) }.not_to change(auto_updates, :installed_version)
    end

    it "restores the staged files and links if writing the receipt fails" do
      allow(auto_updates.tab.tabfile).to receive(:atomic_write).and_raise(Errno::ENOSPC)

      expect { described_class.upgrade_casks!(args:) }.to output(/No space left/).to_stderr
      expect(auto_updates.installed_version).to eq("2.57")
      expect(auto_updates.tab.version).to eq("2.57")
      expect((auto_updates.config.binarydir/"fancy").realpath).to eq((old_cask.staged_path/"bin/fancy").realpath)
    ensure
      Homebrew.failed = false
    end
  end

  context "when the upgrade is a dry run" do
    # Use stub installation for dry-run tests since they mock upgrade_cask
    # and only need to verify installation state, not perform real upgrades.
    # This avoids downloading and extracting archives, significantly speeding up tests.
    let(:renamed_app) { Cask::CaskLoader.load("renamed-app") }

    def renamed_app_new_path = Pathname(renamed_app.config.appdir).join("NewApp.app")

    def renamed_app_old_path = Pathname(renamed_app.config.appdir).join("OldApp.app")

    before do
      [
        "outdated/local-caffeine",
        "outdated/local-transmission-zip",
        "outdated/auto-updates",
        "outdated/version-latest",
        "outdated/renamed-app",
      ].each do |cask_name|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask_name)))
      end

      stub_cask_bundle_version(auto_updates_path, short_version: "2.57", bundle_version: "2057")
    end

    describe "without --greedy" do
      it 'includes "auto_updates true" casks when the installed bundle version is older than the tap version' do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary) do |cask_upgrades, dry_run:|
          expect(dry_run).to be(true)
          expect(cask_upgrades).to include(
            version_change("local-caffeine", "1.2.2", "1.2.3"),
            version_change("local-transmission-zip", "2.60", "2.61"),
            version_change("auto-updates", "2.57", "2.61"),
            version_change("renamed-app", "1.0.0", "2.0.0"),
          )
          expect(cask_upgrades.grep(/version-latest/)).to be_empty
        end

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(local_transmission).to be_installed
        expect(local_transmission_path).to be_a_directory
        expect(local_transmission.installed_version).to eq "2.60"

        expect(renamed_app).to be_installed
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory
        expect(renamed_app.installed_version).to eq "1.0.0"

        described_class.upgrade_casks!(dry_run: true, args:)

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(local_transmission).to be_installed
        expect(local_transmission_path).to be_a_directory
        expect(local_transmission.installed_version).to eq "2.60"

        expect(renamed_app).to be_installed
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory
        expect(renamed_app.installed_version).to eq "1.0.0"
      end

      it 'excludes "auto_updates true" casks when HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set' do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_call_original

        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary) do |cask_upgrades, dry_run:|
          expect(dry_run).to be(true)
          expect(cask_upgrades).to include(
            version_change("local-caffeine", "1.2.2", "1.2.3"),
            version_change("local-transmission-zip", "2.60", "2.61"),
            version_change("renamed-app", "1.0.0", "2.0.0"),
          )
          expect(cask_upgrades.grep(/auto-updates/)).to be_empty
        end

        with_env(HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS: "1") do
          described_class.upgrade_casks!(dry_run: true, args:)
        end
      end

      it "lets HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS override HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS" do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_call_original

        with_env(
          "HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS"    => "1",
          "HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS" => "1",
        ) do
          expect { described_class.upgrade_casks!(dry_run: true, args:) }
            .not_to raise_error
        end
      end

      it "lets HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS override the developer default" do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_call_original

        with_env(
          "HOMEBREW_DEVELOPER"                     => "1",
          "HOMEBREW_UPGRADE_AUTO_UPDATES_CASKS"    => "1",
          "HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS" => "1",
        ) do
          expect { described_class.upgrade_casks!(dry_run: true, args:) }
            .not_to raise_error
        end
      end

      it 'excludes "auto_updates true" casks when the installed bundle matches the tap version' do
        stub_cask_bundle_version(auto_updates_path, short_version: "2.61", bundle_version: "2061")

        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary) do |cask_upgrades, dry_run:|
          expect(dry_run).to be(true)
          expect(cask_upgrades).to include(
            version_change("local-caffeine", "1.2.2", "1.2.3"),
            version_change("local-transmission-zip", "2.60", "2.61"),
            version_change("renamed-app", "1.0.0", "2.0.0"),
          )
          expect(cask_upgrades.grep(/auto-updates/)).to be_empty
        end

        described_class.upgrade_casks!(dry_run: true, args:)
      end

      it "records final cask upgrade summary details" do
        summary_upgrades = []
        summary_deprecated = []
        allow(local_caffeine).to receive(:deprecated?).and_return(true)

        described_class.upgrade_casks!(
          local_caffeine,
          dry_run:              true,
          show_upgrade_summary: false,
          summary_upgrades:,
          summary_deprecated:,
          args:,
        )

        expect(summary_upgrades).to include(version_change("local-caffeine", "1.2.2", "1.2.3"))
        expect(summary_deprecated).to include("local-caffeine")
      end

      it "passes the quit option to cask upgrades" do
        expect(described_class).to receive(:upgrade_cask) do |_, _, **options|
          expect(options[:quit]).to be(false)
        end

        described_class.upgrade_casks!(
          local_caffeine,
          quit:                 false,
          skip_prefetch:        true,
          show_upgrade_summary: false,
          args:,
        )
      end

      it "records upgraded casks without a caveat mode option" do
        upgraded_casks = []

        expect(described_class).to receive(:upgrade_cask) do |_, _, **options|
          expect(options).not_to have_key(:defer_caveats)
        end

        described_class.upgrade_casks!(
          local_caffeine,
          upgraded_casks:,
          skip_prefetch:        true,
          show_upgrade_summary: false,
          args:,
        )

        expect(upgraded_casks).to eq([local_caffeine])
      end

      it "excludes pinned Casks" do
        local_caffeine.pin
        summary_pinned = []

        begin
          expect(described_class).not_to receive(:upgrade_cask)
          expect(described_class).to receive(:show_upgrade_summary) do |cask_upgrades, dry_run:|
            expect(dry_run).to be(true)
            expect(cask_upgrades).to include(
              version_change("local-transmission-zip", "2.60", "2.61"),
              version_change("auto-updates", "2.57", "2.61"),
              version_change("renamed-app", "1.0.0", "2.0.0"),
            )
            expect(cask_upgrades.grep(/local-caffeine/)).to be_empty
          end

          described_class.upgrade_casks!(dry_run: true, quiet: true, summary_pinned:, args:)
          expect(summary_pinned).to include(version_change("local-caffeine", "1.2.2", "1.2.3"))
        ensure
          local_caffeine.unpin
        end
      end

      it "fails and skips explicitly named pinned Casks" do
        local_caffeine.pin

        begin
          expect(described_class).not_to receive(:upgrade_cask)

          expect do
            described_class.upgrade_casks!(local_caffeine, dry_run: true, args:)
          end.to not_to_output.to_stdout
             .and output(/Not upgrading 1 pinned package:.*local-caffeine 1\.2\.2 -> 1\.2\.3/m).to_stderr
          expect(Homebrew).to be_failed
        ensure
          local_caffeine.unpin
          Homebrew.failed = false
        end
      end

      it "would update only the Casks specified in the command line" do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary)
          .with([version_change("local-caffeine", "1.2.2", "1.2.3")], dry_run: true)

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(local_transmission).to be_installed
        expect(local_transmission_path).to be_a_directory
        expect(local_transmission.installed_version).to eq "2.60"

        described_class.upgrade_casks!(local_caffeine, dry_run: true, args:)

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(local_transmission).to be_installed
        expect(local_transmission_path).to be_a_directory
        expect(local_transmission.installed_version).to eq "2.60"
      end

      it 'would update "auto_updates" and "latest" Casks when their tokens are provided in the command line' do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary)
          .with([version_change("local-caffeine", "1.2.2", "1.2.3"),
                 version_change("auto-updates", "2.57", "2.61")], dry_run: true)

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(auto_updates).to be_installed
        expect(auto_updates_path).to be_a_directory
        expect(auto_updates.installed_version).to eq "2.57"

        expect(renamed_app).to be_installed
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory
        expect(renamed_app.installed_version).to eq "1.0.0"

        described_class.upgrade_casks!(local_caffeine, auto_updates, dry_run: true, args:)

        expect(local_caffeine).to be_installed
        expect(local_caffeine_path).to be_a_directory
        expect(local_caffeine.installed_version).to eq "1.2.2"

        expect(auto_updates).to be_installed
        expect(auto_updates_path).to be_a_directory
        expect(auto_updates.installed_version).to eq "2.57"

        expect(renamed_app).to be_installed
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory
        expect(renamed_app.installed_version).to eq "1.0.0"
      end
    end

    describe "with --greedy it checks additional Casks" do
      it 'would include the Casks with "auto_updates true" or "version latest"' do
        version_latest = Cask::CaskLoader.load("version-latest")

        expect(described_class).not_to receive(:upgrade_cask)

        expect(local_caffeine).to have_attributes(installed?: true, installed_version: "1.2.2")
        expect(local_caffeine_path).to be_a_directory

        expect(auto_updates).to have_attributes(installed?: true, installed_version: "2.57")
        expect(auto_updates_path).to be_a_directory

        expect(local_transmission).to have_attributes(installed?: true, installed_version: "2.60")
        expect(local_transmission_path).to be_a_directory

        expect(renamed_app).to have_attributes(installed?: true, installed_version: "1.0.0")
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory

        expect(version_latest).to be_installed
        # Change download sha so that :latest cask decides to update itself
        version_latest.download_sha_path.write("fake download sha")
        expect(version_latest.outdated_download_sha?).to be(true)

        described_class.upgrade_casks!(greedy: true, dry_run: true, args:)

        expect(local_caffeine).to have_attributes(installed?: true, installed_version: "1.2.2")
        expect(local_caffeine_path).to be_a_directory

        expect(auto_updates).to have_attributes(installed?: true, installed_version: "2.57")
        expect(auto_updates_path).to be_a_directory

        expect(local_transmission).to have_attributes(installed?: true, installed_version: "2.60")
        expect(local_transmission_path).to be_a_directory

        expect(renamed_app).to have_attributes(installed?: true, installed_version: "1.0.0")
        expect(renamed_app_old_path).to be_a_directory
        expect(renamed_app_new_path).not_to be_a_directory

        expect(version_latest).to be_installed
        expect(version_latest.outdated_download_sha?).to be(true)
      end

      it 'would update outdated Casks with "auto_updates true"' do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary)
          .with([version_change("auto-updates", "2.57", "2.61")], dry_run: true)

        expect(auto_updates).to be_installed
        expect(auto_updates_path).to be_a_directory
        expect(auto_updates.installed_version).to eq "2.57"

        described_class.upgrade_casks!(auto_updates, dry_run: true, greedy: true, args:)

        expect(auto_updates).to be_installed
        expect(auto_updates_path).to be_a_directory
        expect(auto_updates.installed_version).to eq "2.57"
      end

      it 'would update outdated Casks with "version latest"' do
        version_latest = Cask::CaskLoader.load("version-latest")

        version_latest_paths = [
          Pathname(version_latest.config.appdir).join("Caffeine Mini.app"),
          Pathname(version_latest.config.appdir).join("Caffeine Pro.app"),
        ]
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary)
          .with([version_change("version-latest", "latest", "latest")], dry_run: true)

        expect(version_latest).to be_installed
        expect(version_latest_paths).to all be_a_directory
        expect(version_latest.installed_version).to eq "latest"
        # Change download sha so that :latest cask decides to update itself
        version_latest.download_sha_path.write("fake download sha")
        expect(version_latest.outdated_download_sha?).to be(true)

        described_class.upgrade_casks!(version_latest, dry_run: true, greedy: true, args:)

        expect(version_latest).to be_installed
        expect(version_latest_paths).to all be_a_directory
        expect(version_latest.installed_version).to eq "latest"
        expect(version_latest.outdated_download_sha?).to be(true)
      end
    end
  end

  context "when a cask has broken metadata" do
    before do
      [
        "outdated/local-caffeine",
        "outdated/auto-updates",
      ].each do |cask_name|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask_name)))
      end

      stub_cask_bundle_version(auto_updates_path, short_version: "2.57", bundle_version: "2057")
      allow(Cask::CaskLoader).to receive(:recover_from_installed_caskfile).and_return(nil)
    end

    test_each([["2.60", "2.61"], ["2.61", "2.57"], ["2.62", "2.57"]]) do |app_version, recorded_version|
      it "compares bundle version #{app_version} after recovering the installed definition" do
        stub_cask_bundle_version(auto_updates_path, short_version: app_version)
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile)
          .with(auto_updates.installed_caskfile, any_args)
          .and_raise(Cask::CaskInvalidError.new(auto_updates.token, "broken DSL"))
        expect(Cask::CaskLoader).to receive(:recover_from_installed_caskfile).at_least(:once).and_call_original

        described_class.upgrade_casks!(auto_updates, args:)
        expect(auto_updates.installed_version).to eq(recorded_version)
      end
    end

    it "warns and skips when the installed caskfile raises CaskUnreadableError" do
      allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).and_call_original
      allow(Cask::CaskLoader)
        .to receive(:load_from_installed_caskfile)
        .with(auto_updates.installed_caskfile)
        .and_raise(Cask::CaskUnreadableError.new(auto_updates.token, "syntax error"))

      expect do
        described_class.upgrade_casks!(dry_run: true, args:)
      end.to output(/The cask 'auto-updates' cannot be upgraded as-is/).to_stderr
      expect(Homebrew).not_to be_failed
    end

    it "warns and skips when the installed caskfile raises MethodDeprecatedError" do
      allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).and_call_original
      allow(Cask::CaskLoader)
        .to receive(:load_from_installed_caskfile)
        .with(auto_updates.installed_caskfile)
        .and_raise(MethodDeprecatedError.new)

      expect do
        described_class.upgrade_casks!(dry_run: true, args:)
      end.to output(/The cask 'auto-updates' cannot be upgraded as-is/).to_stderr
    end

    it "fails and skips an explicitly named cask that is not fully installed" do
      # Stub installed? to return false after outdated detection
      # to simulate a cask with a broken metadata directory
      installed_calls = 0
      allow(auto_updates).to receive(:installed?) do
        installed_calls += 1
        installed_calls <= 1
      end
      args.freeze_named_args!([auto_updates.token], cask_options: true, without_api: false)

      expect do
        described_class.upgrade_casks!(auto_updates, dry_run: true, args:)
      end.to output(/Error: The cask 'auto-updates' cannot be upgraded as-is/).to_stderr
      expect(Homebrew).to be_failed
    ensure
      Homebrew.failed = false
    end

    it "warns and skips a cask passed to an upgrade without named casks" do
      # `brew upgrade` passes its prefetched outdated casks without naming them
      installed_calls = 0
      allow(auto_updates).to receive(:installed?) do
        installed_calls += 1
        installed_calls <= 1
      end

      expect do
        described_class.upgrade_casks!(auto_updates, dry_run: true, args:)
      end.to output(/Warning: The cask 'auto-updates' cannot be upgraded as-is/).to_stderr
      expect(Homebrew).not_to be_failed
    end
  end

  context "when releasing quarantine during upgrade" do
    let(:auto_updates_identity) { signing_identity("auto-updates") }

    def signing_identity(token)
      Cask::Quarantine::SigningIdentity.new(
        requirement: %Q(identifier "sh.brew.#{token}" and certificate leaf[subject.OU] = "ABCDE12345"),
      )
    end

    def outdated_auto_updates = Cask::CaskLoader.from_path(cask_path("outdated/auto-updates"))
    def outdated_local_caffeine = Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))

    before do
      [
        "outdated/local-caffeine",
        "outdated/auto-updates",
      ].each do |cask_name|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask_name)))
      end
      stub_cask_bundle_version(auto_updates_path, short_version: "2.57")
    end

    it 'prefetches "auto_updates true" casks with quarantine until signed identity is checked' do
      installer = instance_double(Cask::Installer, cask: auto_updates, check_requirements: nil,
                                                   enqueue_downloads: nil, enqueue_dependency_downloads: nil)

      expect(Cask::Installer).to receive(:new) do |cask, **|
        expect(cask).to eq(auto_updates)
        installer
      end
      expect(described_class).to receive(:upgrade_cask) do |_, _, new_cask_installer:, **|
        expect(new_cask_installer).to equal(installer)
      end

      described_class.upgrade_casks!(auto_updates, show_upgrade_summary: false, args:)
    end

    it "retains installers in a caller-supplied prefetch collection" do
      installer = Cask::Installer.allocate
      prefetched_cask_installers = []
      download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, failed_downloads: [])

      allow(installer).to receive_messages(cask: auto_updates, check_requirements: nil)
      allow(Cask::Installer).to receive(:new).and_return(installer)
      allow(Homebrew::Install).to receive(:enqueue_cask_installers).and_return([installer])
      allow(described_class).to receive(:upgrade_cask)

      described_class.upgrade_casks!(
        auto_updates,
        download_queue:,
        prefetched_cask_installers:,
        show_upgrade_summary:       false,
        args:,
      )

      expect(prefetched_cask_installers).to eq([installer])
    end

    it "releases quarantine when Gatekeeper was already approved and identity matches" do
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(auto_updates_path, auto_updates_identity)
        .and_return(true)

      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => true },
               { auto_updates_path.to_s => false },
             )).to eq(:release)
    end

    it "reports a changed signer when the new app does not satisfy the old designated requirement" do
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(auto_updates_path, auto_updates_identity)
        .and_return(false)

      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => true },
               { auto_updates_path.to_s => false },
             )).to eq(:signer_changed)
    end

    it "reports an unverified signer when the old signing identity is missing" do
      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => nil },
               { auto_updates_path.to_s => true },
               { auto_updates_path.to_s => false },
             )).to eq(:signer_unverified)
    end

    it "reports an unverified signer when the new signing identity is missing" do
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(auto_updates_path, auto_updates_identity)
        .and_return(nil)

      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => true },
               { auto_updates_path.to_s => false },
             )).to eq(:signer_unverified)
    end

    it "reports missing approval when Gatekeeper was not approved" do
      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => false },
               { auto_updates_path.to_s => false },
             )).to eq(:unapproved)
    end

    it "releases quarantine for casks without auto_updates when Gatekeeper was already approved " \
       "and identity matches" do
      local_caffeine_identity = signing_identity("local-caffeine")
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(local_caffeine_path, local_caffeine_identity)
        .and_return(true)

      expect(described_class.quarantine_release_decision(
               outdated_local_caffeine,
               local_caffeine,
               { local_caffeine_path.to_s => local_caffeine_identity },
               { local_caffeine_path.to_s => true },
               { local_caffeine_path.to_s => false },
             )).to eq(:release)
    end

    it "releases quarantine when the old app carried no quarantine attribute at all" do
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(auto_updates_path, auto_updates_identity)
        .and_return(true)

      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => false },
               { auto_updates_path.to_s => true },
             )).to eq(:release)
    end

    it "reports a changed signer for an unquarantined old app whose identity no longer matches" do
      allow(Cask::Quarantine).to receive(:signing_identity_match)
        .with(auto_updates_path, auto_updates_identity)
        .and_return(false)

      expect(described_class.quarantine_release_decision(
               outdated_auto_updates,
               auto_updates,
               { auto_updates_path.to_s => auto_updates_identity },
               { auto_updates_path.to_s => false },
               { auto_updates_path.to_s => true },
             )).to eq(:signer_changed)
    end

    it "reports missing approval for casks without auto_updates when Gatekeeper was not approved" do
      local_caffeine_identity = signing_identity("local-caffeine")

      expect(described_class.quarantine_release_decision(
               outdated_local_caffeine,
               local_caffeine,
               { local_caffeine_path.to_s => local_caffeine_identity },
               { local_caffeine_path.to_s => false },
               { local_caffeine_path.to_s => false },
             )).to eq(:unapproved)
    end
  end

  context "when an upgrade decides on quarantine after install" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
      allow(Cask::Quarantine).to receive_messages(available?: true, status: "0081", cask!: nil, propagate: nil)
    end

    it "inherits quarantine approval when the previous version was already approved" do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.local-caffeine"')
      allow(Cask::Quarantine).to receive_messages(
        user_approved?:         true,
        signing_identity:       identity,
        signing_identity_match: true,
      )

      expect(Cask::Quarantine).to receive(:inherit_user_approval!)
        .with(download_path: local_caffeine_path)

      described_class.upgrade_casks!(local_caffeine, args:)
    end

    it "continues the upgrade when quarantine approval cannot be inherited" do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.local-caffeine"')
      allow(Cask::Quarantine).to receive_messages(
        user_approved?:         true,
        signing_identity:       identity,
        signing_identity_match: true,
      )
      allow(Cask::Quarantine).to receive(:inherit_user_approval!)
        .and_raise(Cask::CaskQuarantineReleaseError.new(local_caffeine_path, "Operation not permitted"))

      expect do
        described_class.upgrade_casks!(local_caffeine, args:)
      end.to output(/couldn't inherit local-caffeine's quarantine approval so macOS may prompt/).to_stderr
    end

    it "reports the skipped quarantine release under --verbose when approval is missing" do
      allow(Cask::Quarantine).to receive_messages(user_approved?: false, inherit_user_approval!: nil)

      expect do
        described_class.upgrade_casks!(local_caffeine, verbose: true, args:)
      end.to output(/local-caffeine wasn't quarantine approved/).to_stdout
    end

    it "reports a changed signer by default so the returning Gatekeeper prompt is explained" do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.local-caffeine"')
      allow(Cask::Quarantine).to receive_messages(
        user_approved?:         true,
        signing_identity:       identity,
        signing_identity_match: false,
        inherit_user_approval!: nil,
      )

      expect do
        described_class.upgrade_casks!(local_caffeine, args:)
      end.to output(/local-caffeine's signer changed so macOS may prompt/).to_stderr
    end

    it "reports an unverified signer by default so the returning Gatekeeper prompt is explained" do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.local-caffeine"')
      allow(Cask::Quarantine).to receive_messages(
        user_approved?:         true,
        signing_identity:       identity,
        signing_identity_match: nil,
        inherit_user_approval!: nil,
      )

      expect do
        described_class.upgrade_casks!(local_caffeine, args:)
      end.to output(/couldn't verify local-caffeine's signer/).to_stderr
    end
  end

  it "warns and skips disabled casks" do
    cask = Cask::CaskLoader.from_path(cask_path("livecheck/livecheck-disabled"))
    InstallHelper.stub_cask_installation(cask)
    allow(cask).to receive(:outdated?).with(greedy: true).and_return(true)
    summary_disabled = []

    expect(described_class).not_to receive(:upgrade_cask)

    expect do
      described_class.upgrade_casks!(cask, dry_run: true, summary_disabled:, args:)
    end.to output(/Not upgrading livecheck-disabled, it is disabled/).to_stderr
    expect(summary_disabled).to eq(["livecheck-disabled"])
  end

  context "when upgrading the same cask twice" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    end

    it "uses the installed metadata version for the second upgrade" do
      described_class.upgrade_casks!(local_caffeine, args:)
      newer_cask = Cask::CaskLoader::FromContentLoader.new(<<~RUBY).load(config: nil)
        cask "local-caffeine" do
          version "1.2.4"
          sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"

          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          homepage "https://brew.sh/"

          app "Caffeine.app"
        end
      RUBY

      expect do
        described_class.upgrade_casks!(newer_cask, args:)
      end.to change(newer_cask, :installed_version).from("1.2.3").to("1.2.4")
    end
  end

  context "when reporting upgrade analytics" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
      allow(CoreCaskTap.instance).to receive(:should_report_analytics?).and_return(true)
      ENV.delete("HOMEBREW_NO_ANALYTICS_THIS_RUN")
      ENV.delete("HOMEBREW_NO_ANALYTICS")
    end

    it "reports a successful upgrade as one cask install" do
      expect(Utils::Analytics).to receive(:deferred_curl)
        .with(anything, array_including(a_string_including("cask_install,", 'package="local-caffeine"')))
        .once

      described_class.upgrade_casks!(local_caffeine, args:)
    end

    it "does not report upgrades from private taps" do
      allow(CoreCaskTap.instance).to receive(:should_report_analytics?).and_return(false)

      expect(Utils::Analytics).not_to receive(:deferred_curl)

      described_class.upgrade_casks!(local_caffeine, args:)
    end

    it "reports a cask whose download couldn't be enqueued for prefetching" do
      allow(Homebrew::Install).to receive(:enqueue_cask_installers).and_return([])

      expect(Utils::Analytics).to receive(:deferred_curl)
        .with(anything, array_including(a_string_including("cask_install,", 'package="local-caffeine"')))
        .once

      described_class.upgrade_casks!(local_caffeine, args:)
    end

    it "reports a cask whose fallback download only succeeds on retry" do
      download_attempts = 0
      allow_any_instance_of(Cask::Installer).to receive(:download).and_wrap_original do |original, *args, **kwargs|
        download_attempts += 1
        raise Cask::CaskError, "download failed" if download_attempts == 1

        original.call(*args, **kwargs)
      end

      expect(Utils::Analytics).to receive(:deferred_curl)
        .with(anything, array_including(a_string_including("cask_install,", 'package="local-caffeine"')))
        .once

      described_class.upgrade_casks!(local_caffeine, args:, skip_prefetch: true)
    end
  end

  it "rechecks conflicts right before each upgrade after downloading the casks" do
    Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    calls = []
    allow_any_instance_of(Cask::Installer).to receive(:check_conflicts) { calls << :check_conflicts }
    allow(described_class).to receive(:upgrade_cask) { calls << :upgrade_cask }

    described_class.upgrade_casks!(local_caffeine, args:, skip_prefetch: true)

    expect(calls).to eq([:check_conflicts, :check_conflicts, :upgrade_cask])
  end

  context "when quarantine support is unavailable" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    end

    it "upgrades without reading quarantine metadata" do
      allow(Cask::Quarantine).to receive(:available?).and_return(false)
      expect(Cask::Quarantine).not_to receive(:detect)

      expect { described_class.upgrade_casks!(local_caffeine, args:) }
        .to change(local_caffeine, :installed_version).from("1.2.2").to("1.2.3")
    end
  end

  context "when upgrading after a forced upgrade without a cask receipt" do
    before do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))
    end

    it "uses the forced upgrade metadata for the next upgrade" do
      receipt_path = local_caffeine.metadata_main_container_path/AbstractTab::FILENAME
      receipt_path.unlink
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("local-caffeine").and_return(
        instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new("local-caffeine") {
          app "Caffeine.app"
        }),
      )

      expect(receipt_path).not_to exist
      expect(Cask::CaskLoader.load_from_installed_caskfile(local_caffeine.installed_caskfile).artifacts)
        .to include(an_instance_of(Cask::Artifact::App))

      described_class.upgrade_casks!(local_caffeine, force: true, args:)

      expect(receipt_path).to exist
      expect(local_caffeine.tab.installed_on_request).to be(true)
      expect(Cask::CaskLoader.load_from_installed_caskfile(local_caffeine.installed_caskfile).artifacts)
        .to include(an_instance_of(Cask::Artifact::App))

      newer_cask = Cask::CaskLoader::FromContentLoader.new(<<~RUBY).load(config: nil)
        cask "local-caffeine" do
          version "1.2.4"
          sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"

          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          homepage "https://brew.sh/"

          app "Caffeine.app"
        end
      RUBY

      expect do
        described_class.upgrade_casks!(newer_cask, args:)
      end.to change(newer_cask, :installed_version).from("1.2.3").to("1.2.4")
    end
  end

  it "keeps the installed version of a :latest cask when the upgrade stops before staging" do
    version_latest = Cask::CaskLoader.load("version-latest")

    Cask::Installer.new(version_latest).install
    version_latest.download_sha_path.write("changed")
    installed_caskfile = version_latest.installed_caskfile
    allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("App Management access denied")

    expect { described_class.upgrade_casks!(version_latest, args:) }
      .to output(/App Management access denied/).to_stderr
    expect(installed_caskfile).to exist
    expect(version_latest.staged_path/"Caffeine Mini.app").to be_a_symlink
  end

  context "when an upgrade fails after installing artifacts" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    end

    it "keeps the old cask receipt" do
      receipt_path = local_caffeine.metadata_main_container_path/AbstractTab::FILENAME

      expect(JSON.parse(receipt_path.read).dig("source", "version")).to eq("1.2.2")

      allow_any_instance_of(Cask::Installer).to receive(:finalize_upgrade)
        .and_raise(Cask::CaskError, "finalize failed")

      expect do
        described_class.upgrade_casks!(local_caffeine, args:)
      end.to output(/local-caffeine: finalize failed/).to_stderr

      expect(JSON.parse(receipt_path.read).dig("source", "version")).to eq("1.2.2")
    end
  end

  context "when an upgrade failed" do
    # These tests perform actual upgrades and test rollback behavior,
    # so they need full real installations.
    before do
      [
        "outdated/bad-checksum",
        "outdated/will-fail-if-upgraded",
      ].each do |cask|
        Cask::Installer.new(Cask::CaskLoader.from_path(cask_path(cask))).install
      end
    end

    def output_reverted
      Regexp.new <<~EOS
        Warning: Reverting upgrade for Cask .*
      EOS
    end

    it "restores the old Cask if the upgrade failed" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      will_fail_if_upgraded_path = Pathname(will_fail_if_upgraded.config.appdir).join("container")

      expect(will_fail_if_upgraded).to be_installed
      expect(will_fail_if_upgraded_path).to be_a_file
      expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(output_reverted).to_stderr

      expect(will_fail_if_upgraded).to be_installed
      expect(will_fail_if_upgraded_path).to be_a_file
      expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"
      expect(will_fail_if_upgraded.staged_path).not_to exist
    end

    it "does not restore the old Cask if the upgrade failed pre-install" do
      bad_checksum = Cask::CaskLoader.load("bad-checksum")
      bad_checksum_path = Pathname(bad_checksum.config.appdir).join("Caffeine.app")

      expect(bad_checksum).to be_installed
      expect(bad_checksum_path).to be_a_directory
      expect(bad_checksum.installed_version).to eq "1.2.2"

      expect do
        described_class.upgrade_casks!(bad_checksum, args:)
      end.to output(/bad-checksum: Download failed/).to_stderr.and(not_to_output(output_reverted).to_stderr)

      expect(bad_checksum).to be_installed
      expect(bad_checksum_path).to be_a_directory
      expect(bad_checksum.installed_version).to eq "1.2.2"
      expect(bad_checksum.staged_path).not_to exist
    end

    it "removes the pre-staged download if the upgrade failed before staging" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("quit failed")

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(/Error: will-fail-if-upgraded: quit failed/).to_stderr

      expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"
      expect(HOMEBREW_TEMP_CASKROOM/"will-fail-if-upgraded").not_to exist
    end

    it "removes the pre-staged download if rolling back the upgrade also failed" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("quit failed")
      allow_any_instance_of(Cask::Installer).to receive(:purge_versioned_files).and_raise("rollback failed")

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(/rollback failed.*Error: will-fail-if-upgraded: quit failed/m).to_stderr

      expect(HOMEBREW_TEMP_CASKROOM/"will-fail-if-upgraded").not_to exist
    end

    it "reports the original upgrade error, not a failure that occurs while rolling back" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      allow_any_instance_of(Cask::Installer).to receive(:revert_upgrade).and_raise("rollback failed")

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(/Error: will-fail-if-upgraded: /).to_stderr
    end

    it "keeps the old Cask if reinstalling its artifacts while rolling back failed" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      will_fail_if_upgraded_path = Pathname(will_fail_if_upgraded.config.appdir).join("container")
      allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_wrap_original do |original, **kwargs|
        original.call(**kwargs)
        will_fail_if_upgraded_path.write("replaced during the upgrade")
      end

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(/also failed: Cask::CaskError: It seems there is already an App/).to_stderr

      expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"
    end
  end

  context "when there were multiple failures" do
    # This test exercises upgrade error handling, so it needs installed Casks.
    before do
      [
        "outdated/bad-checksum",
        "outdated/local-transmission-zip",
        "outdated/bad-checksum2",
      ].each do |cask|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask)))
      end

      bad_checksum_2_path = Pathname(Cask::CaskLoader.load("bad-checksum2").config.appdir).join("container")
      FileUtils.rm_rf(bad_checksum_2_path)
      FileUtils.touch(bad_checksum_2_path)
    end

    it "does not end the upgrade process" do
      summary_upgrades = []
      upgraded_tokens = []
      bad_checksum = Cask::CaskLoader.load("bad-checksum")
      bad_checksum_path = Pathname(bad_checksum.config.appdir).join("Caffeine.app")

      bad_checksum_2 = Cask::CaskLoader.load("bad-checksum2")
      bad_checksum_2_path = Pathname(bad_checksum_2.config.appdir).join("container")

      expect(bad_checksum).to be_installed
      expect(bad_checksum_path).to be_a_directory
      expect(bad_checksum.installed_version).to eq "1.2.2"

      expect(local_transmission).to be_installed
      expect(local_transmission_path).to be_a_directory
      expect(local_transmission.installed_version).to eq "2.60"

      expect(bad_checksum_2).to be_installed
      expect(bad_checksum_2_path).to be_a_file
      expect(bad_checksum_2.installed_version).to eq "1.2.2"

      allow(described_class).to receive(:upgrade_cask) do |_, new_cask, **|
        upgraded_tokens << new_cask.token
        raise Cask::CaskError, "failed" if new_cask.token.start_with?("bad-checksum")

        InstallHelper.stub_cask_installation(new_cask)
      end

      expect do
        described_class.upgrade_casks!(args:, skip_prefetch: true, summary_upgrades:)
      end.to output(/bad-checksum: failed.*bad-checksum2: failed/m).to_stderr

      expect(upgraded_tokens).to contain_exactly("bad-checksum", "bad-checksum2", "local-transmission-zip")
      expect(summary_upgrades).to contain_exactly(version_change("local-transmission-zip", "2.60", "2.61"))

      expect(bad_checksum).to be_installed
      expect(bad_checksum_path).to be_a_directory
      expect(bad_checksum.installed_version).to eq "1.2.2"
      expect(bad_checksum.staged_path).not_to exist

      expect(local_transmission).to be_installed
      expect(local_transmission_path).to be_a_directory
      expect(local_transmission.installed_version).to eq "2.61"

      expect(bad_checksum_2).to be_installed
      expect(bad_checksum_2_path).to be_a_file
      expect(bad_checksum_2.installed_version).to eq "1.2.2"
      expect(bad_checksum_2.staged_path).not_to exist
    end
  end

  context "when an outdated cask is incompatible" do
    before do
      [
        "outdated/local-caffeine",
        "outdated/local-transmission-zip",
      ].each do |cask|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask)))
      end
    end

    it "continues upgrading compatible casks" do
      summary_upgrades = []
      upgraded_tokens = []
      incompatible_installer = instance_double(Cask::Installer)
      compatible_installer = instance_double(Cask::Installer, cask:                         local_transmission,
                                                              enqueue_dependency_downloads: nil)

      allow(incompatible_installer).to receive(:check_requirements)
        .and_raise(Cask::CaskError, "local-caffeine: This cask does not run on macOS versions older than Tahoe.")
      allow(compatible_installer).to receive_messages(check_requirements: nil, enqueue_downloads: nil,
                                                      enqueue_dependency_downloads: nil)
      allow(Cask::Installer).to receive(:new) do |cask, **|
        if cask.token == "local-caffeine"
          incompatible_installer
        else
          compatible_installer
        end
      end
      allow(described_class).to receive(:upgrade_cask) do |_, new_cask, **|
        upgraded_tokens << new_cask.token
      end

      expect do
        described_class.upgrade_casks!(
          local_caffeine, local_transmission,
          show_upgrade_summary: false,
          summary_upgrades:,
          args:
        )
      end.to output(/local-caffeine: This cask does not run on macOS versions older than Tahoe\./).to_stderr

      expect(upgraded_tokens).to eq(["local-transmission-zip"])
      expect(summary_upgrades).to eq([version_change("local-transmission-zip", "2.60", "2.61")])
    end

    it "reports prefetched requirement errors alongside compatible casks" do
      summary_upgrades = []
      upgraded_tokens = []
      cask_error = Cask::CaskError.new(
        "local-caffeine: This cask does not run on macOS versions older than Tahoe.",
      )

      allow(described_class).to receive(:upgrade_cask) do |_, new_cask, **|
        upgraded_tokens << new_cask.token
      end

      expect do
        described_class.upgrade_casks!(
          local_transmission,
          skip_prefetch:        true,
          show_upgrade_summary: false,
          summary_upgrades:,
          prefetched_errors:    [cask_error],
          args:,
        )
      end.to output(/#{Regexp.escape(cask_error.message)}/).to_stderr

      expect(upgraded_tokens).to eq(["local-transmission-zip"])
      expect(summary_upgrades).to eq([version_change("local-transmission-zip", "2.60", "2.61")])
    end
  end
end
