# typed: true
# frozen_string_literal: true

require "cask/upgrade"

RSpec.describe Cask::Upgrade, :cask do
  def auto_updates_path = Pathname(auto_updates.config.appdir).join("MyFancyApp.app")
  sig { returns(Cask::Cask) }
  subject(:auto_updates) { Cask::CaskLoader.load("auto-updates") }

  let(:local_transmission) { Cask::CaskLoader.load("local-transmission-zip") }
  sig { returns(Cask::Cask) }
  let(:local_caffeine) { Cask::CaskLoader.load("local-caffeine") }
  sig { returns(Homebrew::CLI::Args) }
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

  describe ".upgrade_cask" do
    let(:environment) { mktmpdir/"reopened-app-environment" }
    let(:launch_services_commands) { [] }

    before do
      ENV["TMPDIR"] = ENV["HOMEBREW_TEMP"] = "/private/tmp"
      environment
      old_cask = Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))
      Cask::Installer.new(old_cask).install
      uninstall = Cask::Artifact::Uninstall.new(old_cask)
      uninstall.bundle_ids_to_reopen << "my.fancy.package.app"
      old_cask.artifacts.add(uninstall)

      allow(FileTest).to receive(:executable?).and_call_original
      allow(FileTest).to receive(:executable?).with(end_with("/lsregister")).and_return(true)
      allow(described_class).to receive(:system) { |*command| launch_services_commands << command }
      allow(described_class).to receive(:system).with("open", "-b", "my.fancy.package.app", any_args)
                                                .and_wrap_original do |system, *_, **options|
        system.call(RbConfig.ruby, "-e", 'puts ENV.values_at("TMPDIR", "HOMEBREW_TEMP").compact',
                    **options, out: environment.to_s)
      end

      described_class.upgrade_cask(
        old_cask, local_caffeine,
        binaries: nil, force: nil, require_sha: nil, quit: true, skip_cask_deps: nil, verbose: nil,
        download_queue: instance_double(Homebrew::DownloadQueue), new_cask_installer: Cask::Installer.new(local_caffeine)
      )
    end

    it "registers and reopens apps without inheriting Homebrew's temporary directory", :aggregate_failures do
      expect(environment.read).to be_empty
      expect(launch_services_commands).to contain_exactly([end_with("/lsregister"), "-f", local_caffeine_path.to_s])
    end
  end

  describe ".greedy_casks" do
    it "splits HOMEBREW_UPGRADE_GREEDY_CASKS into tokens" do
      ENV["HOMEBREW_UPGRADE_GREEDY_CASKS"] = "local-caffeine  auto-updates"

      expect(described_class.greedy_casks).to eq(%w[local-caffeine auto-updates])
    end
  end

  describe ".outdated_casks" do
    it "warns about and skips installed casks that are disabled", :aggregate_failures do
      allow(Cask::Caskroom).to receive(:casks)
        .and_return([Cask::CaskLoader.from_path(cask_path("livecheck/livecheck-disabled"))])
      summary_disabled = []

      expect do
        expect(described_class.outdated_casks([], args:, force: false, quiet: false, summary_disabled:)).to be_empty
      end.to output(/Not upgrading livecheck-disabled, it is disabled/).to_stderr
      expect(summary_disabled).to eq(["livecheck-disabled"])
    end

    it "explains that a named cask without a fixed version has an unchanged download", :aggregate_failures do
      version_latest = Cask::CaskLoader.load("version-latest")
      InstallHelper.stub_cask_installation(version_latest)
      allow(version_latest).to receive(:outdated_download_sha?).and_return(false)

      expect do
        expect(described_class.outdated_casks([version_latest], args:, force: false, quiet: false)).to be_empty
      end.to output(/Not upgrading version-latest, the downloaded artifact has not changed/).to_stderr
    end
  end

  describe ".upgrade_pairs" do
    before { ENV.delete("HOMEBREW_NO_ENV_HINTS") }

    after { Homebrew.failed = false }

    it "refuses to upgrade casks with a manual installer", :aggregate_failures do
      manual_installer_cask = Cask::CaskLoader.load("with-installer-manual")

      expect { expect(described_class.upgrade_pairs([manual_installer_cask], args:)).to be_empty }
        .to output(/Not upgrading these casks because they require manual installation:/).to_stderr
        .and output("with-installer-manual\n").to_stdout
      expect(Homebrew).to be_failed
    end

    context "with an installed outdated cask" do
      before { InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))) }

      it "suggests --greedy when no self-updating cask is upgraded" do
        expect { described_class.upgrade_pairs([local_caffeine], args:) }
          .to output(<<~EOS).to_stdout
            Some self-updating apps and casks without a fixed version may require
            `--greedy`, `HOMEBREW_UPGRADE_GREEDY` or `HOMEBREW_UPGRADE_GREEDY_CASKS`.
            Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
          EOS
      end

      it "suggests --greedy-latest when only self-updating casks are included" do
        expect { described_class.upgrade_pairs([local_caffeine], args:, greedy_auto_updates: true) }
          .to output(/To include casks without a fixed version, pass `--greedy-latest`\./).to_stdout
      end

      it "suggests --greedy-auto-updates when only casks without a fixed version are included" do
        expect { described_class.upgrade_pairs([local_caffeine], args:, greedy_latest: true) }
          .to output(/Some self-updating apps may require `--greedy-auto-updates`\./).to_stdout
      end

      it "only suggests --greedy-latest when HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set" do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(false)

        expect { described_class.upgrade_pairs([local_caffeine], args:) }
          .to output(<<~EOS).to_stdout
            To include casks without a fixed version, pass `--greedy-latest`.
            Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
          EOS
      end

      it "prints no hints for --greedy-latest when HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set" do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(false)

        expect { described_class.upgrade_pairs([local_caffeine], args:, greedy_latest: true) }
          .not_to output.to_stdout
      end

      it "prints no hints for HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS when no installed cask is version :latest" do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_return(false)

        expect { described_class.upgrade_pairs([local_caffeine], args:, latest_cask_installed: false) }
          .not_to output.to_stdout
      end

      it "only suggests --greedy-auto-updates when no installed cask is version :latest" do
        expect { described_class.upgrade_casks!(dry_run: true, args:) }
          .to output(<<~EOS).to_stdout
            Some self-updating apps may require `--greedy-auto-updates`.
            Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
            ==> Would upgrade 1 outdated package:
            local-caffeine 1.2.2 -> 1.2.3
          EOS
      end

      it "suggests --greedy for a cask that became version :latest after it was installed" do
        installed_version_latest = Cask::CaskLoader.load("version-latest")
        allow(installed_version_latest).to receive(:version).and_return(Cask::DSL::Version.new("1.0"))
        InstallHelper.stub_cask_installation(installed_version_latest)

        expect { described_class.upgrade_casks!(dry_run: true, args:) }
          .to output(<<~EOS).to_stdout
            Some self-updating apps and casks without a fixed version may require
            `--greedy`, `HOMEBREW_UPGRADE_GREEDY` or `HOMEBREW_UPGRADE_GREEDY_CASKS`.
            Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
            ==> Would upgrade 1 outdated package:
            local-caffeine 1.2.2 -> 1.2.3
          EOS
      end
    end
  end

  context "with no version for the current platform" do
    let(:cask) do
      Homebrew::SimulateSystem.with(os: :linux) do
        Cask::Cask.new("macos-only") do
          on_macos { version "1.2.3" }
        end
      end
    end

    it "warns and excludes casks", :aggregate_failures do
      expect do
        expect(described_class.outdated_casks([cask], args:, force: true, quiet: false))
          .to be_empty
      end.to output(/Not upgrading macos-only, no version is available for the current platform/).to_stderr
    end
  end

  context "when the app has updated itself" do
    subject(:old_cask) { Cask::CaskLoader.from_path(cask_path("outdated/auto-updates")) }

    before do
      [old_cask, auto_updates].each do |cask|
        cask.artifacts.add(Cask::Artifact::Binary.from_args(cask, Pathname("bin/fancy")))
        cask.artifacts.add(Cask::Artifact::Pkg.from_args(cask, "helper.pkg"))
      end
      auto_updates.artifacts.add(Cask::Artifact::Zap.from_args(auto_updates, trash: "~/Library/Caches/fancy"))
      InstallHelper.stub_cask_installation(old_cask)
      (old_cask.staged_path/"bin").mkpath
      (old_cask.staged_path/"bin/fancy").write("installed binary")
      (auto_updates.config.binarydir/"fancy").make_relative_symlink(old_cask.staged_path/"bin/fancy")
      stub_cask_bundle_version(auto_updates_path, short_version: "2.61", bundle_version: "2061")
      allow(Cask::Caskroom).to receive(:casks).and_return([auto_updates])
    end

    context "with an updated definition" do
      let!(:install_time) { old_cask.install_time }

      let!(:receipt) { JSON.parse(old_cask.tab.tabfile.read) }

      before { described_class.upgrade_casks!(args:) }

      it "updates the installed artifacts" do
        installed = auto_updates.installed_caskfile&.then do |path|
          Cask::CaskLoader.load_from_installed_caskfile(path, api_fallback: false)
        end
        expect(installed&.artifacts&.grep(Cask::Artifact::Zap))
          .to contain_exactly(have_attributes(to_args: [{ trash: "~/Library/Caches/fancy" }]))
      end

      it "updates the receipt without reinstalling or changing its tap", :aggregate_failures do
        receipt.fetch("source").merge!("version" => "2.61", "path" => auto_updates.sourcefile_path.to_s)
        receipt["uninstall_artifacts"] = JSON.parse(auto_updates.artifacts_list(uninstall_only: true).to_json)
        expect(auto_updates.tab.tabfile&.then { |tabfile| JSON.parse(tabfile.read) }).to eq(receipt)
        expect(auto_updates.install_time).to eq(install_time)
        expect(auto_updates.installed_version).to eq("2.61")
      end

      it "updates Caskroom paths", :aggregate_failures do
        expect(old_cask.metadata_versioned_path).not_to exist
        expect(old_cask.staged_path).not_to exist
        expect((auto_updates.config.binarydir/"fancy").realpath)
          .to eq((auto_updates.staged_path/"bin/fancy").realpath)
      end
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

    it "does not record a newer app's versions against the older cask version" do
      stub_cask_bundle_version(auto_updates_path, short_version: "2.62", bundle_version: "2062")
      described_class.upgrade_casks!(args:)

      expect(auto_updates.tab.source).not_to include("bundle_short_version", "bundle_version")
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
      auto_updates.artifacts.add(Cask::Artifact::Pkg.from_args(auto_updates, "new.pkg"))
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

    it "restores the staged files and links if writing the receipt fails", :aggregate_failures do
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
    subject(:renamed_app) { Cask::CaskLoader.load("renamed-app") }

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

    def expect_original_apps
      expect(local_caffeine).to have_attributes(installed?: true, installed_version: "1.2.2")
      expect(local_transmission).to have_attributes(installed?: true, installed_version: "2.60")
      expect(auto_updates).to have_attributes(installed?: true, installed_version: "2.57")
      expect(renamed_app).to have_attributes(installed?: true, installed_version: "1.0.0")
      expect([local_caffeine_path, local_transmission_path, auto_updates_path, renamed_app_old_path])
        .to all(be_a_directory)
      expect(renamed_app_new_path).not_to be_a_directory
    end

    shared_context "without --greedy" do
      def expect_dry_run(exclude:)
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to receive(:show_upgrade_summary) do |cask_upgrades, dry_run:|
          expect(dry_run).to be(true)
          expected = {
            "local-caffeine"         => version_change("local-caffeine", "1.2.2", "1.2.3"),
            "local-transmission-zip" => version_change("local-transmission-zip", "2.60", "2.61"),
            "auto-updates"           => version_change("auto-updates", "2.57", "2.61"),
            "renamed-app"            => version_change("renamed-app", "1.0.0", "2.0.0"),
          }
          expect(cask_upgrades).to include(*expected.except(exclude).values)
          expect(cask_upgrades.grep(/#{exclude}/)).to be_empty
        end
      end

      let(:pinned_warning) { /Not upgrading 1 pinned package:.*local-caffeine 1\.2\.2$/m }
    end

    describe "without --greedy" do
      include_context "without --greedy"

      it 'includes "auto_updates true" casks when the installed bundle version is older than the tap version',
         :aggregate_failures do
        expect_dry_run(exclude: "version-latest")
        expect_original_apps

        described_class.upgrade_casks!(dry_run: true, args:)

        expect_original_apps
      end

      it 'excludes "auto_updates true" casks when HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS is set',
         :aggregate_failures do
        allow(Homebrew::EnvConfig).to receive(:upgrade_auto_updates_casks?).and_call_original
        expect_dry_run(exclude: "auto-updates")
        with_env(HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS: "1") { described_class.upgrade_casks!(dry_run: true, args:) }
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

      it 'excludes "auto_updates true" casks when the installed bundle matches the tap version',
         :aggregate_failures do
        stub_cask_bundle_version(auto_updates_path, short_version: "2.61", bundle_version: "2061")
        expect_dry_run(exclude: "auto-updates")
        described_class.upgrade_casks!(dry_run: true, args:)
      end

      it "passes the quit option to cask upgrades", :aggregate_failures do
        expect(described_class).to receive(:upgrade_cask).with(anything, anything, hash_including(quit: false))
        described_class.upgrade_casks!(local_caffeine, quit: false, skip_prefetch: true, show_upgrade_summary: false,
                                       args:)
      end

      it "records upgraded casks without a caveat mode option", :aggregate_failures do
        upgraded_casks = []
        expect(described_class).to receive(:upgrade_cask).with(anything, anything, hash_not_including(:defer_caveats))
        described_class.upgrade_casks!(local_caffeine, upgraded_casks:, skip_prefetch: true,
                                       show_upgrade_summary: false, args:)
        expect(upgraded_casks).to eq([local_caffeine])
      end
    end

    describe "without --greedy with a pinned Cask" do
      include_context "without --greedy"

      before { local_caffeine.pin }

      after do
        local_caffeine.unpin
        Homebrew.failed = false
      end

      it "excludes it from upgrades" do
        summary_pinned = []
        expect_dry_run(exclude: "local-caffeine")
        described_class.upgrade_casks!(dry_run: true, quiet: true, summary_pinned:, args:)
        expect(summary_pinned).to include(version_change("local-caffeine", "1.2.2"))
      end

      it "fails and skips an explicitly named pinned Cask", :aggregate_failures do
        expect(described_class).not_to receive(:upgrade_cask)
        expect { described_class.upgrade_casks!(local_caffeine, dry_run: true, args:) }
          .to not_to_output.to_stdout.and output(pinned_warning).to_stderr
        expect(Homebrew).to be_failed
      end
    end

    describe "without --greedy with specific casks on the command line" do
      include_context "without --greedy"

      let(:upgrade_summary) do
        receive(:show_upgrade_summary)
          .with([version_change("local-caffeine", "1.2.2", "1.2.3")], dry_run: true)
      end

      it "would update only those casks", :aggregate_failures do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to upgrade_summary

        expect_original_apps

        described_class.upgrade_casks!(local_caffeine, dry_run: true, args:)

        expect_original_apps
      end
    end

    describe "without --greedy with explicit auto-updating and latest tokens" do
      include_context "without --greedy"

      let(:upgrade_summary) do
        receive(:show_upgrade_summary)
          .with([version_change("local-caffeine", "1.2.2", "1.2.3"),
                 version_change("auto-updates", "2.57", "2.61")], dry_run: true)
      end

      it "would update both casks",
         :aggregate_failures do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to upgrade_summary

        expect_original_apps

        described_class.upgrade_casks!(local_caffeine, auto_updates, dry_run: true, args:)

        expect_original_apps
      end
    end

    describe "without --greedy with a completed upgrade" do
      subject(:summary_upgrades) { [] }

      let(:summary_deprecated) { [] }

      before do
        allow(local_caffeine).to receive(:deprecated?).and_return(true)

        described_class.upgrade_casks!(
          local_caffeine,
          dry_run:              true,
          show_upgrade_summary: false,
          summary_upgrades:,
          summary_deprecated:,
          args:,
        )
      end

      it "records final cask summary details" do
        expect([summary_upgrades, summary_deprecated])
          .to match([include(version_change("local-caffeine", "1.2.2", "1.2.3")), include("local-caffeine")])
      end
    end

    shared_context "with --greedy it checks additional Casks" do
      subject(:version_latest) { Cask::CaskLoader.load("version-latest") }

      def mark_latest_outdated
        expect(version_latest).to be_installed
        # Change the download SHA so that the :latest cask decides to update itself.
        version_latest.download_sha_path.write("fake download sha")
        expect(version_latest.outdated_download_sha?).to be(true)
      end

      def expect_latest_installed
        expect(version_latest).to be_installed
        expect(version_latest.outdated_download_sha?).to be(true)
      end

      let(:latest_summary) do
        receive(:show_upgrade_summary).with([version_change("version-latest", "latest", "latest")], dry_run: true)
      end

      def expect_latest_paths
        version_latest_paths = [
          Pathname(version_latest.config.appdir).join("Caffeine Mini.app"),
          Pathname(version_latest.config.appdir).join("Caffeine Pro.app"),
        ]
        expect(version_latest_paths).to all be_a_directory
        expect(version_latest.installed_version).to eq "latest"
      end
    end

    describe "with --greedy it checks additional Casks" do
      include_context "with --greedy it checks additional Casks"

      it "leaves all installed apps unchanged during a greedy dry run" do
        expect(described_class).not_to receive(:upgrade_cask)
        expect_original_apps
        mark_latest_outdated
        described_class.upgrade_casks!(greedy: true, dry_run: true, args:)
        expect_original_apps
      end

      it "leaves the latest version outdated after a greedy dry run" do
        mark_latest_outdated
        described_class.upgrade_casks!(greedy: true, dry_run: true, args:)
        expect_latest_installed
      end

      it "reports an outdated latest version in the dry run summary", :aggregate_failures do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to latest_summary
        mark_latest_outdated
        described_class.upgrade_casks!(version_latest, dry_run: true, greedy: true, args:)
        expect_latest_installed
      end

      it "keeps the latest version and app directories in place" do
        expect_latest_paths
        mark_latest_outdated
        described_class.upgrade_casks!(version_latest, dry_run: true, greedy: true, args:)
        expect_latest_paths
      end
    end

    describe "with --greedy it checks additional Casks with outdated auto-updating casks" do
      include_context "with --greedy it checks additional Casks"

      let(:upgrade_summary) do
        receive(:show_upgrade_summary)
          .with([version_change("auto-updates", "2.57", "2.61")], dry_run: true)
      end

      it "would update them", :aggregate_failures do
        expect(described_class).not_to receive(:upgrade_cask)
        expect(described_class).to upgrade_summary

        expect_original_apps

        described_class.upgrade_casks!(auto_updates, dry_run: true, greedy: true, args:)

        expect_original_apps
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
      context "with bundle version #{app_version}" do
        before do
          stub_cask_bundle_version(auto_updates_path, short_version: app_version)
          allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile)
            .with(auto_updates.installed_caskfile, any_args)
            .and_raise(Cask::CaskInvalidError.new(auto_updates.token, "broken DSL"))
        end

        it "compares versions after recovering the installed definition" do
          aggregate_failures do
            expect(Cask::CaskLoader).to receive(:recover_from_installed_caskfile).at_least(:once).and_call_original

            described_class.upgrade_casks!(auto_updates, args:)
            expect(auto_updates.installed_version).to eq(recorded_version)
          end
        end
      end
    end

    context "when the installed caskfile raises CaskUnreadableError" do
      before do
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).and_call_original
        allow(Cask::CaskLoader)
          .to receive(:load_from_installed_caskfile).with(auto_updates.installed_caskfile)
          .and_raise(Cask::CaskUnreadableError.new(auto_updates.token, "syntax error"))
      end

      it "warns and skips", :aggregate_failures do
        expect { described_class.upgrade_casks!(dry_run: true, args:) }
          .to output(/Could not load the installed metadata for auto-updates/).to_stderr
        expect(Homebrew).not_to be_failed
      end
    end

    context "when the installed caskfile raises MethodDeprecatedError" do
      before do
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).and_call_original
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile)
          .with(auto_updates.installed_caskfile)
          .and_raise(MethodDeprecatedError.new)
      end

      it "warns and skips" do
        expect { described_class.upgrade_casks!(dry_run: true, args:) }
          .to output(/Could not load the installed metadata for auto-updates/).to_stderr
      end
    end

    describe ".upgrade_casks!" do
      before do
        # Stub installed? to return false after outdated detection
        # to simulate a cask with a broken metadata directory
        installed_calls = 0
        allow(auto_updates).to receive(:installed?) do
          installed_calls += 1
          installed_calls <= 1
        end
        args.freeze_named_args!([auto_updates.token], cask_options: true, without_api: false)
      end

      it "fails and skips an explicitly named cask that is not fully installed", :aggregate_failures do
        expect { described_class.upgrade_casks!(auto_updates, dry_run: true, args:) }
          .to output(/Error: Could not load the installed metadata for auto-updates/).to_stderr
        expect(Homebrew).to be_failed
      end
    end

    context "without named casks" do
      before do
        # `brew upgrade` passes its prefetched outdated casks without naming them
        installed_calls = 0
        allow(auto_updates).to receive(:installed?) do
          installed_calls += 1
          installed_calls <= 1
        end
      end

      it "warns and skips a cask passed to an upgrade", :aggregate_failures do
        expect { described_class.upgrade_casks!(auto_updates, dry_run: true, args:) }
          .to output(/Warning: Could not load the installed metadata for auto-updates/).to_stderr
        expect(Homebrew).not_to be_failed
      end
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

    context "with an auto-updating Cask" do
      subject(:installer) do
        instance_double(Cask::Installer, cask: auto_updates, check_requirements: nil,
                                                     enqueue_downloads: nil, enqueue_dependency_downloads: nil)
      end

      it "prefetches its installer", :aggregate_failures do
        expect(Cask::Installer).to receive(:new).with(auto_updates, anything).and_return(installer)
        expect(described_class).to receive(:upgrade_cask)
          .with(anything, anything, hash_including(new_cask_installer: equal(installer)))
        described_class.upgrade_casks!(auto_updates, show_upgrade_summary: false, args:)
      end
    end

    context "with a caller-supplied prefetch collection" do
      subject(:prefetched_cask_installers) { [] }

      let!(:installer) { Cask::Installer.allocate }

      before do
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
      end

      it "retains installers in the collection" do
        expect(prefetched_cask_installers).to eq([installer])
      end
    end

    context "when Gatekeeper was already approved and identity matches" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(auto_updates_path, auto_updates_identity)
                                                                   .and_return(true)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => true },
          { auto_updates_path.to_s => false },
        )
      end

      it "releases quarantine" do
        expect(decision).to eq(:release)
      end
    end

    context "when the new app does not satisfy the old designated requirement" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(auto_updates_path, auto_updates_identity)
                                                                   .and_return(false)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => true },
          { auto_updates_path.to_s => false },
        )
      end

      it "reports a changed signer" do
        expect(decision).to eq(:signer_changed)
      end
    end

    context "when the old signing identity is missing" do
      subject(:decision) do
        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => nil },
          { auto_updates_path.to_s => true },
          { auto_updates_path.to_s => false },
        )
      end

      it "reports an unverified signer" do
        expect(decision).to eq(:signer_unverified)
      end
    end

    context "when the new signing identity is missing" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(auto_updates_path, auto_updates_identity)
                                                                   .and_return(nil)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => true },
          { auto_updates_path.to_s => false },
        )
      end

      it "reports an unverified signer" do
        expect(decision).to eq(:signer_unverified)
      end
    end

    context "when Gatekeeper was not approved" do
      subject(:decision) do
        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => false },
          { auto_updates_path.to_s => false },
        )
      end

      it "reports missing approval" do
        expect(decision).to eq(:unapproved)
      end
    end

    context "with a cask without auto_updates and matching identity" do
      subject(:decision) do
        local_caffeine_identity = signing_identity("local-caffeine")
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(local_caffeine_path, local_caffeine_identity)
                                                                   .and_return(true)

        described_class.quarantine_release_decision(
          outdated_local_caffeine,
          local_caffeine,
          { local_caffeine_path.to_s => local_caffeine_identity },
          { local_caffeine_path.to_s => true },
          { local_caffeine_path.to_s => false },
        )
      end

      it "releases quarantine for casks without auto_updates when Gatekeeper was already approved " \
         "and identity matches" do
        expect(decision).to eq(:release)
      end
    end

    context "when the old app carried no quarantine attribute at all" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(auto_updates_path, auto_updates_identity)
                                                                   .and_return(true)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => false },
          { auto_updates_path.to_s => true },
        )
      end

      it "releases quarantine" do
        expect(decision).to eq(:release)
      end
    end

    context "with an unquarantined old app with a mismatched identity" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).with(auto_updates_path, auto_updates_identity)
                                                                   .and_return(false)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => false },
          { auto_updates_path.to_s => true },
        )
      end

      it "reports a changed signer" do
        expect(decision).to eq(:signer_changed)
      end
    end

    context "when comparing the signing identities fails" do
      subject(:decision) do
        allow(Cask::Quarantine).to receive(:signing_identity_match).and_raise(Errno::ENOENT)

        described_class.quarantine_release_decision(
          outdated_auto_updates,
          auto_updates,
          { auto_updates_path.to_s => auto_updates_identity },
          { auto_updates_path.to_s => true },
          { auto_updates_path.to_s => false },
        )
      end

      it "skips the decision" do
        expect(decision).to eq(:skip)
      end
    end

    context "with a cask without auto_updates or Gatekeeper approval" do
      subject(:decision) do
        local_caffeine_identity = signing_identity("local-caffeine")

        described_class.quarantine_release_decision(
          outdated_local_caffeine,
          local_caffeine,
          { local_caffeine_path.to_s => local_caffeine_identity },
          { local_caffeine_path.to_s => false },
          { local_caffeine_path.to_s => false },
        )
      end

      it "reports missing approval" do
        expect(decision).to eq(:unapproved)
      end
    end
  end

  context "when an upgrade decides on quarantine after install" do
    include Context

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

    it "explains in debug output that an unquarantined previous version is approved to match" do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.local-caffeine"')
      allow(Cask::Quarantine).to receive_messages(
        user_approved?: false, detect: false, signing_identity: identity, signing_identity_match: true,
        inherit_user_approval!: nil
      )

      expect { with_context(debug: true) { described_class.upgrade_casks!(local_caffeine, args:) } }
        .to output(/local-caffeine wasn't quarantined so approving the new version to match\./).to_stderr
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
      end.to output(/Could not inherit local-caffeine's quarantine approval\.\nmacOS may prompt/).to_stderr
    end

    it "reports the skipped quarantine release under --verbose when approval is missing" do
      allow(Cask::Quarantine).to receive_messages(user_approved?: false, inherit_user_approval!: nil)

      expect do
        described_class.upgrade_casks!(local_caffeine, verbose: true, args:)
      end.to output(/local-caffeine wasn't quarantine approved/).to_stdout
    end

    it "only reports the skipped quarantine release in debug output without --verbose" do
      allow(Cask::Quarantine).to receive_messages(user_approved?: false, inherit_user_approval!: nil)

      expect { with_context(debug: true) { described_class.upgrade_casks!(local_caffeine, args:) } }
        .to output(/local-caffeine wasn't quarantine approved/).to_stderr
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
      end.to output(/Could not verify local-caffeine's signer\.\nmacOS may prompt/).to_stderr
    end
  end

  describe ".upgrade_casks!" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("livecheck/livecheck-disabled")) }

    before do
      InstallHelper.stub_cask_installation(cask)
      allow(cask).to receive(:outdated?).with(greedy: true).and_return(true)
    end

    it "warns and skips disabled casks", :aggregate_failures do
      summary_disabled = []

      expect(described_class).not_to receive(:upgrade_cask)

      expect { described_class.upgrade_casks!(cask, dry_run: true, summary_disabled:, args:) }
        .to output(/Not upgrading livecheck-disabled, it is disabled/).to_stderr
      expect(summary_disabled).to eq(["livecheck-disabled"])
    end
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

  context "when upgrading downloaded casks" do
    before { Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install }

    it "rechecks conflicts right before each upgrade" do
      calls = []
      allow_any_instance_of(Cask::Installer).to receive(:check_conflicts) { calls << :check_conflicts }
      allow(described_class).to receive(:upgrade_cask) { calls << :upgrade_cask }

      described_class.upgrade_casks!(local_caffeine, args:, skip_prefetch: true)

      expect(calls).to eq([:check_conflicts, :check_conflicts, :upgrade_cask])
    end
  end

  context "when quarantine support is unavailable" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    end

    it "upgrades without reading quarantine metadata", :aggregate_failures do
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

    context "without a receipt for the previously installed cask" do
      let(:receipt_path) { local_caffeine.metadata_main_container_path/AbstractTab::FILENAME }

      before do
        receipt_path.unlink
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("local-caffeine").and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new("local-caffeine") {
            app "Caffeine.app"
          }),
        )
      end

      def expect_installed_app
        installed = local_caffeine.installed_caskfile&.then do |path|
          Cask::CaskLoader.load_from_installed_caskfile(path)
        end
        expect(installed&.artifacts).to include(an_instance_of(Cask::Artifact::App))
      end

      it "writes a receipt for a forced upgrade", :aggregate_failures do
        expect(receipt_path).not_to exist
        expect_installed_app
        described_class.upgrade_casks!(local_caffeine, force: true, args:)
        expect(receipt_path).to exist
        expect(local_caffeine.tab.installed_on_request).to be(true)
      end

      it "uses the forced upgrade metadata for a later upgrade" do
        described_class.upgrade_casks!(local_caffeine, force: true, args:)
        expect_installed_app
        newer_cask = Cask::CaskLoader::FromContentLoader.new(<<~RUBY).load(config: nil)
          cask "local-caffeine" do
            version "1.2.4"
            sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"

            url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
            homepage "https://brew.sh/"

            app "Caffeine.app"
          end
        RUBY
        expect { described_class.upgrade_casks!(newer_cask, args:) }
          .to change(newer_cask, :installed_version).from("1.2.3").to("1.2.4")
      end
    end
  end

  context "when the upgrade stops before staging" do
    subject(:version_latest) { Cask::CaskLoader.load("version-latest") }

    let(:installed_caskfile) { version_latest.installed_caskfile }

    before do
      Cask::Installer.new(version_latest).install
      version_latest.download_sha_path.write("changed")
      installed_caskfile
      allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("App Management access denied")
    end

    it "keeps the installed version of a :latest cask", :aggregate_failures do
      expect { described_class.upgrade_casks!(version_latest, args:) }
        .to output(/App Management access denied/).to_stderr
      expect(installed_caskfile).to exist
      expect(version_latest.staged_path/"Caffeine Mini.app").to be_a_symlink
    end
  end

  context "when an upgrade fails after installing artifacts" do
    before do
      Cask::Installer.new(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))).install
    end

    it "keeps the old cask receipt", :aggregate_failures do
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

    def expect_installed_cask(cask, path, matcher)
      expect(cask).to be_installed
      expect(path).to matcher
      expect(cask.installed_version).to eq "1.2.2"
    end

    let!(:will_fail_if_upgraded) { Cask::CaskLoader.load("will-fail-if-upgraded") }

    context "when the upgrade fails" do
      let(:will_fail_if_upgraded) { Cask::CaskLoader.load("will-fail-if-upgraded") }

      def will_fail_if_upgraded_path = Pathname(will_fail_if_upgraded.config.appdir).join("container")

      it "restores the old cask", :aggregate_failures do
        expect_installed_cask(will_fail_if_upgraded, will_fail_if_upgraded_path, be_a_file)
        expect { described_class.upgrade_casks!(will_fail_if_upgraded, args:) }.to output(output_reverted).to_stderr
        expect_installed_cask(will_fail_if_upgraded, will_fail_if_upgraded_path, be_a_file)
        expect(will_fail_if_upgraded.staged_path).not_to exist
      end
    end

    context "when the upgrade fails before installation" do
      subject(:bad_checksum) { Cask::CaskLoader.load("bad-checksum") }

      def bad_checksum_path = Pathname(bad_checksum.config.appdir).join("Caffeine.app")

      it "does not restore the old cask", :aggregate_failures do
        expect_installed_cask(bad_checksum, bad_checksum_path, be_a_directory)
        expect { described_class.upgrade_casks!(bad_checksum, args:) }
          .to output(/bad-checksum: Download failed/).to_stderr.and(not_to_output(output_reverted).to_stderr)
        expect_installed_cask(bad_checksum, bad_checksum_path, be_a_directory)
        expect(bad_checksum.staged_path).not_to exist
      end
    end

    it "removes the pre-staged download if the upgrade failed before staging", :aggregate_failures do
      allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("quit failed")

      expect { described_class.upgrade_casks!(will_fail_if_upgraded, args:) }
        .to output(/Error: will-fail-if-upgraded: quit failed/).to_stderr

      expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"
      expect(HOMEBREW_TEMP_CASKROOM/"will-fail-if-upgraded").not_to exist
    end

    context "if rolling back the upgrade also failed" do
      let!(:will_fail_if_upgraded) { Cask::CaskLoader.load("will-fail-if-upgraded") }

      before do
        allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_raise("quit failed")
        allow_any_instance_of(Cask::Installer).to receive(:purge_versioned_files).and_raise("rollback failed")
      end

      it "removes the pre-staged download", :aggregate_failures do
        expect { described_class.upgrade_casks!(will_fail_if_upgraded, args:) }
          .to output(/rollback failed.*Error: will-fail-if-upgraded: quit failed/m).to_stderr

        expect(HOMEBREW_TEMP_CASKROOM/"will-fail-if-upgraded").not_to exist
      end
    end

    it "reports the original upgrade error, not a failure that occurs while rolling back" do
      will_fail_if_upgraded = Cask::CaskLoader.load("will-fail-if-upgraded")
      allow_any_instance_of(Cask::Installer).to receive(:revert_upgrade).and_raise("rollback failed")

      expect do
        described_class.upgrade_casks!(will_fail_if_upgraded, args:)
      end.to output(/Error: will-fail-if-upgraded: /).to_stderr
    end

    context "if reinstalling its artifacts while rolling back failed" do
      let(:will_fail_if_upgraded) { Cask::CaskLoader.load("will-fail-if-upgraded") }

      before do
        will_fail_if_upgraded_path = Pathname(will_fail_if_upgraded.config.appdir).join("container")
        allow_any_instance_of(Cask::Installer).to receive(:start_upgrade).and_wrap_original do |original, **kwargs|
          original.call(**kwargs)
          will_fail_if_upgraded_path.write("replaced during the upgrade")
        end
      end

      it "keeps the old Cask", :aggregate_failures do
        expect { described_class.upgrade_casks!(will_fail_if_upgraded, args:) }
          .to output(/also failed: Cask::CaskError: It seems there is already an App/).to_stderr

        expect(will_fail_if_upgraded.installed_version).to eq "1.2.2"
      end
    end
  end

  context "when there were multiple failures" do
    subject(:summary_upgrades) { [] }

    let(:bad_checksum_casks) { %w[bad-checksum bad-checksum2].map { |token| Cask::CaskLoader.load(token) } }

    let(:upgraded_tokens) { [] }

    # This test exercises upgrade error handling, so it needs installed Casks.
    before do
      [
        "outdated/bad-checksum",
        "outdated/local-transmission-zip",
        "outdated/bad-checksum2",
      ].each do |cask|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask)))
      end

      bad_checksum_2_path = bad_checksum_casks.fetch(1).config.appdir/"container"
      FileUtils.rm_rf(bad_checksum_2_path)
      FileUtils.touch(bad_checksum_2_path)

      allow(described_class).to receive(:upgrade_cask) do |_, new_cask, **|
        upgraded_tokens << new_cask.token
        raise Cask::CaskError, "failed" if new_cask.token.start_with?("bad-checksum")

        InstallHelper.stub_cask_installation(new_cask)
      end
    end

    def expect_installed_casks(transmission_version)
      bad_checksum, bad_checksum_2 = bad_checksum_casks
      expect(bad_checksum_casks).to all(have_attributes(installed?: true, installed_version: "1.2.2"))
      expect(bad_checksum.config.appdir/"Caffeine.app").to be_a_directory
      expect(bad_checksum_2.config.appdir/"container").to be_a_file
      expect(local_transmission).to have_attributes(installed?: true, installed_version: transmission_version)
      expect(local_transmission_path).to be_a_directory
    end

    it "does not end the upgrade process", :aggregate_failures do
      expect_installed_casks("2.60")
      expect { described_class.upgrade_casks!(args:, skip_prefetch: true, summary_upgrades:) }
        .to output(/bad-checksum: failed.*bad-checksum2: failed/m).to_stderr
      expect([upgraded_tokens, summary_upgrades, bad_checksum_casks.map(&:staged_path)]).to match([
        contain_exactly("bad-checksum", "bad-checksum2", "local-transmission-zip"),
        contain_exactly(version_change("local-transmission-zip", "2.60", "2.61")),
        all(have_attributes(exist?: false)),
      ])
      expect_installed_casks("2.61")
    end
  end

  context "when an outdated cask is incompatible" do
    subject(:cask_error) do
      Cask::CaskError.new("local-caffeine: This cask does not run on macOS versions older than Tahoe.")
    end

    let(:summary_upgrades) { [] }

    let(:upgraded_tokens) { [] }

    def upgrade_options
      {
        skip_prefetch:        true,
        show_upgrade_summary: false,
        summary_upgrades:,
        prefetched_errors:    [cask_error],
        args:,
      }
    end

    before do
      [
        "outdated/local-caffeine",
        "outdated/local-transmission-zip",
      ].each do |cask|
        InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path(cask)))
      end

      allow(described_class).to receive(:upgrade_cask) { |_, new_cask, **| upgraded_tokens << new_cask.token }
    end

    def expect_transmission_upgrade
      expect(upgraded_tokens).to eq(["local-transmission-zip"])
      expect(summary_upgrades).to eq([version_change("local-transmission-zip", "2.60", "2.61")])
    end

    context "with one incompatible cask" do
      subject(:upgrade_options) do
        {
          show_upgrade_summary: false, summary_upgrades:, args:
        }
      end

      before do
        incompatible_installer = instance_double(Cask::Installer)
        compatible_installer = instance_double(
          Cask::Installer, cask: local_transmission, check_requirements: nil,
                           enqueue_downloads: nil, enqueue_dependency_downloads: nil
        )
        allow(incompatible_installer).to receive(:check_requirements)
          .and_raise(Cask::CaskError, "local-caffeine: This cask does not run on macOS versions older than Tahoe.")
        allow(Cask::Installer).to receive(:new).and_return(compatible_installer)
        allow(Cask::Installer).to receive(:new).with(local_caffeine, any_args).and_return(incompatible_installer)
      end

      it "continues upgrading compatible casks", :aggregate_failures do
        expect { described_class.upgrade_casks!(local_caffeine, local_transmission, **upgrade_options) }
          .to output(/local-caffeine: This cask does not run on macOS versions older than Tahoe\./).to_stderr
        expect_transmission_upgrade
      end
    end

    it "reports prefetched requirement errors alongside compatible casks", :aggregate_failures do
      expect { described_class.upgrade_casks!(local_transmission, **upgrade_options) }
        .to output(/#{Regexp.escape(cask_error.message)}/).to_stderr
      expect_transmission_upgrade
    end
  end

  it "warns when the installed cask metadata cannot be found" do
    expect { described_class.upgrade_pairs([local_caffeine], args:) }
      .to output(/Could not load the installed metadata for local-caffeine/).to_stderr
  end
end
