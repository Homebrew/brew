# typed: true
# frozen_string_literal: true

require "cask/upgrade"
require "cmd/shared_examples/args_parse"
require "cmd/upgrade"
require "cmd/shared_examples/reinstall_pkgconf_if_needed"

RSpec.describe Homebrew::Cmd::UpgradeCmd do
  subject(:dependent) { formula("python@3.14", url: "https://brew.sh/python@3.14-3.14.5.tar.gz") }

  sig { returns(Homebrew::Cmd::UpgradeCmd) }
  let(:cmd) { described_class.new([]) }

  include FileUtils

  def stub_resolved_items(cmd, items)
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return(items)
  end

  it_behaves_like "parseable arguments"

  it "loads upgrade help without the formula or cask installers" do
    expect(Utils.safe_popen_read(
             *HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
             "-rglobal", "-rcmd/upgrade", "-e", <<~'RUBY'
               Homebrew::Cmd::UpgradeCmd.parser
               puts $LOADED_FEATURES.grep(%r{/(?:formula_installer|cask/installer)\.rb$})
             RUBY
           )).to be_empty
  end

  context "when an upgrade dry run requires trust" do
    let(:test_cmd) { described_class.new(["--dry-run", "testball", "thirdparty/foo/bar"]) }

    before do
      allow(test_cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
        .with(method: :resolve)
        .and_raise(Homebrew::UntrustedTapError, "Run `brew trust --formula thirdparty/foo/bar`.")
    end

    it "lists all requested packages", :aggregate_failures do
      expect(Homebrew::Trust).not_to receive(:trust_fully_qualified_items!)

      expect do
        test_cmd.run
      end.to output(<<~EOS).to_stdout.and output(%r{brew trust --formula thirdparty/foo/bar}).to_stderr
        ==> Requested packages (full plan requires trust)
        testball
        thirdparty/foo/bar
      EOS
      expect(Homebrew).to have_failed
    end
  end

  context "with fully qualified named items" do
    let(:test_cmd) { described_class.new(["thirdparty/foo/bar"]) }

    it "trusts the items before resolving them" do
      allow(test_cmd.args.named).to receive(:present?).and_return(true)
      stub_resolved_items(test_cmd, [])
      allow(test_cmd).to receive_messages(upgrade_outdated_formulae!: true, upgrade_outdated_casks!: false)

      expect(Homebrew::Trust).to receive(:trust_fully_qualified_items!).with(test_cmd.args.named, type: nil,
                                                                                                  ask:  true)

      test_cmd.run
    end
  end

  def install_formula_version(name, version, optlinked: false)
    keg_path = HOMEBREW_CELLAR/name/version
    keg_path.mkpath
    tab = Tab.empty
    tab.tabfile = keg_path/AbstractTab::FILENAME
    tab.write
    return unless optlinked

    (HOMEBREW_PREFIX/"opt").mkpath
    FileUtils.ln_s(keg_path, HOMEBREW_PREFIX/"opt/#{name}")
  end

  def install_head_formula_version(name, commit, installed_stable_version: "1.0", current_stable_version: "1.1")
    write_formula name, <<~RUBY
      url "https://brew.sh/#{name}-#{current_stable_version}"
      head "https://brew.sh/#{name}.git", using: :git
    RUBY

    keg_path = HOMEBREW_CELLAR/name/"HEAD-#{commit}"
    keg_path.mkpath
    tab = Tab.empty
    tab.tabfile = keg_path/AbstractTab::FILENAME
    tab.source["spec"] = "head"
    tab.source["versions"] = {
      "stable"                => installed_stable_version,
      "head"                  => "HEAD",
      "version_scheme"        => 0,
      "compatibility_version" => nil,
    }
    tab.write

    (HOMEBREW_PREFIX/"opt").mkpath
    FileUtils.ln_s(keg_path, HOMEBREW_PREFIX/"opt/#{name}")
    Formula.clear_cache
  end

  def write_formula(name, content)
    Formulary.find_formula_in_tap(name, CoreTap.instance).tap do |path|
      path.dirname.mkpath
      path.write <<~RUBY
        class #{Formulary.class_s(name)} < Formula
        #{content.gsub(/^(?!$)/, "  ")}
        end
      RUBY
      CoreTap.instance.clear_cache
    end
  end

  def setup_pinned_dependency_upgrade
    write_formula "pinned-dep", <<~RUBY
      url "https://brew.sh/pinned-dep-2.0"
    RUBY
    install_formula_version "pinned-dep", "1.0", optlinked: true
    Formula["pinned-dep"].pin

    write_formula "needs-pinned-dep", <<~RUBY
      url "https://brew.sh/needs-pinned-dep-2.0"
      depends_on "pinned-dep"
    RUBY
    install_formula_version "needs-pinned-dep", "1.0", optlinked: true
  end

  def stub_formula_upgrade_installers
    allow(Homebrew::Upgrade).to receive(:formula_installers) do |formulae, **|
      formulae.map { |formula| FormulaInstaller.new(formula) }
    end
    allow(Homebrew::Install).to receive(:enqueue_formulae) { |formulae_installer, **| formulae_installer }
    allow(Homebrew::Upgrade).to receive_messages(upgrade_formulae: [], upgrade_dependents: [])
  end

  describe "--vulnerable" do
    before do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      write_formula "act", <<~RUBY
        url "https://github.com/nektos/act/archive/refs/tags/v0.2.84.tar.gz"
      RUBY
      install_formula_version "act", "0.2.80", optlinked: true
      FileUtils.cp(TEST_FIXTURE_DIR/"vulns/sbom.spdx.json", HOMEBREW_CELLAR/"act/0.2.80")
      require "vulns"
      allow(Homebrew::Vulns::OSV).to receive_messages(
        query_batch:   [[{ "id" => "CVE-TEST" }]],
        vulnerability: { "id" => "CVE-TEST", "database_specific" => { "severity" => "HIGH" } },
      )
    end

    it "previews upgrades for vulnerable formulae" do
      expect { described_class.new(["--vulnerable", "--dry-run"]).run }
        .to output(/act.*0.2.80.*0.2.84/m).to_stdout
    end

    it "does not fall back to upgrading everything when no findings meet the severity" do
      cmd = described_class.new(["--vulnerable", "--severity=critical", "--yes"])
      expect(cmd).not_to receive(:upgrade_outdated_formulae!)
      cmd.run
    end

    it "fails before upgrading when installed source metadata is missing" do
      (HOMEBREW_CELLAR/"act/0.2.80/sbom.spdx.json").unlink
      expect { described_class.new(["--vulnerable", "--yes"]).run }
        .to raise_error(/Incomplete vulnerability scan/)
    end

    it "retains pins in the upgrade plan" do
      Formula["act"].pin
      expect { described_class.new(["--vulnerable", "--dry-run"]).run }
        .to output(/Pinned.*act/m).to_stdout
    end

    it "rejects cask vulnerability filtering" do
      expect { described_class.new(["--vulnerable", "--cask"]) }.to raise_error(UsageError)
    end
  end

  context "with a formula and a cask" do
    def formula_name = "testball_bottle"

    let(:formula_rack) { HOMEBREW_CELLAR/formula_name }

    let(:old_cask_download) { write_test_file(HOMEBREW_CACHE/"Cask/local-upgrade-test--1.0", "cached") }

    before do
      setup_test_formula formula_name
      dir = mktmpdir
      (dir/"local-upgrade-test.rb").write <<~RUBY
        cask "local-upgrade-test" do
          version "1.0"
          sha256 :no_check
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          stage_only true
        end
      RUBY
      (CoreCaskTap.instance.cask_dir/"local-upgrade-test.rb").write <<~RUBY
        cask "local-upgrade-test" do
          version "2.0"
          sha256 :no_check
          url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
          stage_only true
        end
      RUBY
      CoreCaskTap.instance.clear_cache
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(dir/"local-upgrade-test.rb"))
      old_cask_download

      (formula_rack/"0.0.1/foo").mkpath
    end

    it "upgrades both packages", :aggregate_failures, :cask, :integration_test do
      expect { brew "upgrade", formula_name, "local-upgrade-test" }.to be_a_success

      expect(formula_rack/"0.1").to be_a_directory
      expect(formula_rack/"0.0.1").not_to exist
      expect(Cask::CaskLoader.load("local-upgrade-test").installed_version).to eq("2.0")
      expect(old_cask_download).not_to exist
    end
  end

  context "with a checksum mismatch during download" do
    let(:formula_name) { "testball" }

    let(:formula_rack) { HOMEBREW_CELLAR/formula_name }

    before do
      tarball = TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz"
      write_formula formula_name, <<~RUBY
        url "file://#{tarball}"
        version "0.2"
        sha256 "#{"bad0" * 16}"
      RUBY
      (formula_rack/"0.1/foo").mkpath
    end

    it "does not upgrade the formula", :aggregate_failures, :integration_test do
      expect { brew "upgrade" }
        .to output(/reports different checksum/).to_stderr
        .and not_to_output(/Upgrading testball/).to_stdout.and be_a_failure

      expect(formula_rack/"0.2").not_to exist
    end
  end

  # links newer version when upgrade was interrupted
  context "when upgrade was interrupted" do
    let(:formula_name) { "testball_bottle" }

    let(:formula_rack) { HOMEBREW_CELLAR/formula_name }

    before do
      write_formula formula_name, <<~RUBY
        url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
        sha256 TESTBALL_SHA256

        bottle do
          root_url "file://#{TEST_FIXTURE_DIR}/bottles"
          sha256 cellar: :any_skip_relocation, all: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      RUBY
      install_formula_version formula_name, "0.1"
    end

    it "links a newer Formula version", :aggregate_failures do
      expect { described_class.new([]).run }.not_to raise_error

      expect(formula_rack/"0.1").to be_a_directory
      expect(HOMEBREW_PREFIX/"opt/#{formula_name}").to be_a_symlink
      expect(HOMEBREW_PREFIX/"var/homebrew/linked/#{formula_name}").to be_a_symlink
    end
  end

  # refuses to upgrade a forbidden formula
  context "with a forbidden formula" do
    let(:formula_name) { "testball_bottle" }

    let(:formula_rack) { HOMEBREW_CELLAR/formula_name }

    before do
      write_formula formula_name, <<~RUBY
        url "https://brew.sh/#{formula_name}-0.1"
      RUBY
      (formula_rack/"0.0.1/foo").mkpath
      ENV["HOMEBREW_FORBIDDEN_FORMULAE"] = formula_name
    end

    it "refuses the upgrade", :aggregate_failures do
      expect { described_class.new([formula_name]).run }
        .to not_to_output(%r{#{formula_rack}/0\.1}o).to_stdout
        .and output(/#{formula_name} was forbidden/).to_stderr
      expect(Homebrew).to have_failed
      expect(formula_rack/"0.1").not_to exist
    end
  end

  it "upgrades a named formula installed below the minimum version" do
    write_formula "minimum-version-formula", <<~RUBY
      url "https://brew.sh/minimum-version-formula-1.2.3"
    RUBY
    install_formula_version "minimum-version-formula", "1.2.2", optlinked: true

    expect { described_class.new(["minimum-version-formula", "--min-version=1.2.3", "--dry-run"]).run }
      .to output(/minimum-version-formula 1\.2\.2 -> 1\.2\.3/).to_stdout
  end

  context "with a formula-only upgrade without a prompt" do
    before do
      write_formula "gh", <<~RUBY
        url "https://brew.sh/gh-2.95.0"
      RUBY
      write_formula "visual-studio-code", <<~RUBY
        url "https://brew.sh/visual-studio-code-1.125.1"
      RUBY
      install_formula_version "gh", "2.93.0", optlinked: true
      install_formula_version "visual-studio-code", "1.111.0", optlinked: true
      stub_formula_upgrade_installers
      allow(Homebrew::Upgrade).to receive(:upgrade_formulae) do |installers, **|
        installers.each { |installer| Homebrew.messages.package_installed(installer.formula.full_name, 0.0) }
        installers
      end
      stub_upgrade_cleanup
    end

    it "aligns the summary", :no_api do
      expect { described_class.new(["--yes", "--formula", "gh", "visual-studio-code"]).run }
        .to output(<<~EOS).to_stdout
          ==> Upgraded 2 requested outdated packages
          gh                  2.93.0  -> 2.95.0   (from source)
          visual-studio-code  1.111.0 -> 1.125.1  (from source)
        EOS
    end
  end

  it "describes unresolved HEAD formula upgrades as latest HEAD", :no_api do
    install_head_formula_version "head-formula", "1234567"
    cmd = described_class.new(["--yes", "--formula", "head-formula"])

    expect(cmd.formula_version_changes(cmd.args.named.to_resolved_formulae))
      .to eq([version_change("head-formula", "HEAD-1234567", "latest HEAD")])
  end

  it "describes fetched HEAD formula upgrades with the resolved commit", :no_api do
    install_head_formula_version "head-formula", "1234567"
    allow_any_instance_of(Formula).to receive(:latest_head_pkg_version).and_return(PkgVersion.parse("HEAD-7654321"))
    cmd = described_class.new(["--yes", "--fetch-HEAD", "--formula", "head-formula"])

    expect(cmd.formula_version_changes(cmd.args.named.to_resolved_formulae))
      .to eq([version_change("head-formula", "HEAD-1234567", "HEAD-7654321")])
  end

  context "with an unchanged fetched HEAD" do
    let(:warning) { "Warning: head-formula HEAD-1234567 already installed\n" }

    before do
      install_head_formula_version "head-formula", "1234567"
      allow_any_instance_of(Formula).to receive(:latest_head_pkg_version).and_return(PkgVersion.parse("HEAD-1234567"))
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)
      allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
      allow(Homebrew.messages).to receive(:display_messages)
    end

    it "skips the upgrade", :aggregate_failures, :no_api do
      expect(Homebrew::Upgrade).not_to receive(:formula_installers)
      expect { described_class.new(["--yes", "--fetch-HEAD", "--formula", "head-formula"]).run }
        .to not_to_output(/Upgrading/).to_stdout
                                      .and output(satisfy { |stderr| stderr.scan(warning).one? }).to_stderr
    end
  end

  context "with a named formula installed at --minimum-version" do
    before do
      write_formula "minimum-version-formula", <<~RUBY
        url "https://brew.sh/minimum-version-formula-1.2.4"
      RUBY
      install_formula_version "minimum-version-formula", "1.2.3", optlinked: true
    end

    it "does not upgrade the formula" do
      expect { described_class.new(["minimum-version-formula", "--minimum-version=1.2.3", "--dry-run"]).run }
        .to not_to_output(/Would upgrade/).to_stdout
        .and output(
          /Not upgrading minimum-version-formula, the installed version is not below the minimum version 1\.2\.3/,
        ).to_stderr
    end

    it "does not select the formula when upgrading everything", :no_api do
      expect(described_class.new(["--minimum-version=1.2.3"]).formulae_upgrade_context([])).to be_nil
    end
  end

  describe "#formulae_upgrade_context" do
    let(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.2") }

    it "requires build tools to build from source" do
      allow(DevelopmentTools).to receive(:installed?).and_return(false)

      expect { described_class.new(["--build-from-source"]).formulae_upgrade_context([test_formula]) }
        .to raise_error(BuildFlagsError, /^  --build-from-source\nrequires build tools, but none are installed\.$/)
    end

    it "warns about building from source" do
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
      expect(Homebrew::Install).to receive(:warn_on_build_from_source)

      described_class.new(["--build-from-source"]).formulae_upgrade_context([])
    end

    it "fails for a formula that is not installed", :aggregate_failures do
      expect { cmd.formulae_upgrade_context([test_formula]) }.to output("Error: testball not installed\n").to_stderr
      expect(Homebrew).to have_failed
    end
  end

  context "with an outdated formula", :no_api do
    before do
      write_formula "gh", <<~RUBY
        url "https://brew.sh/gh-2.95.0"
      RUBY
      install_formula_version "gh", "2.93.0", optlinked: true
      stub_formula_upgrade_installers
      allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    end

    it "announces the upgrade and lists the version changes when not asking" do
      expect { described_class.new(["--yes"]).formulae_upgrade_context([Formula["gh"]]) }
        .to output("==> Upgrading 1 outdated package:\ngh 2.93.0 -> 2.95.0\n").to_stdout
    end

    it "asks before upgrading it by name when that needs other packages", :aggregate_failures do
      allow(Homebrew::Upgrade).to receive(:upgrade_formulae) { |installers, **| installers }
      allow(Homebrew::Install).to receive(:formulae_ask_prompt_needed?).and_return(true)
      expect(Homebrew::Install).to receive(:ask).with(action: "upgrade")

      expect { described_class.new(["gh"]).preview_upgrades([Formula["gh"]], nil) }.to output(<<~EOS).to_stdout
        ==> Would upgrade 1 requested outdated package
        gh 2.93.0 -> 2.95.0 (from source)
      EOS
    end
  end

  it "requires a named formula to build from source" do
    expect { described_class.new(["--build-from-source"]).run }
      .to raise_error(ArgumentError, "`--build-from-source` requires at least one formula")
  end

  it "fails instead of raising when outdated casks cannot be listed for prefetching", :aggregate_failures do
    allow(Cask::Upgrade).to receive(:outdated_casks).and_raise("cask lookup failed")

    expect do
      expect(cmd.prefetch_outdated_casks!([], download_queue: upgrade_download_queue)).to be(false)
    end.to output("Error: cask lookup failed\n").to_stderr
  end

  it "warns once for a named formula that is already up-to-date" do
    write_formula "up-to-date-formula", <<~RUBY
      url "https://brew.sh/up-to-date-formula-1.2.3"
    RUBY
    install_formula_version "up-to-date-formula", "1.2.3", optlinked: true

    warning = "Warning: up-to-date-formula 1.2.3 already installed\n"
    expect { described_class.new(["up-to-date-formula"]).run }
      .to output(satisfy { |stderr| stderr.scan(warning).one? }).to_stderr
  end

  it "warns once for a named cask that is already up-to-date", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))

    warning = "Warning: Not upgrading local-caffeine, the latest version is already installed\n"
    expect { described_class.new(["--cask", "local-caffeine"]).run }
      .to output(satisfy { |stderr| stderr.scan(warning).one? }).to_stderr
  end

  context "with pinned formulae", :no_api do
    before do
      write_formula "pinnedball", <<~RUBY
        url "https://brew.sh/pinnedball-2.0"
      RUBY
      install_formula_version "pinnedball", "1.0"
      Formula["pinnedball"].pin
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)
      allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
      allow(Homebrew.messages).to receive(:display_messages)
    end

    after { Formula["pinnedball"].unpin }

    test_each([[], ["--yes"], ["--dry-run"]]) do |flags|
      it "lists pinned formula versions once with flags #{flags.inspect}" do
        expect { described_class.new(["--formula", *flags]).run }
          .to output("==> 1 Pinned package not upgraded\npinnedball 1.0\n").to_stdout
          .and not_to_output(/Not upgrading.*pinned/).to_stderr
      end
    end

    it "fails for an explicitly named pinned formula with --quiet" do
      expect { described_class.new(["pinnedball", "--quiet"]).run }
        .to change(Homebrew, :failed?).from(false).to(true)
    end
  end

  context "with pinned casks", :cask do
    test_each([[], ["--yes"], ["--dry-run"]]) do |flags|
      context "with pinned casks and flags #{flags.inspect}" do
        before do
          %w[local-caffeine local-transmission-zip].each do |token|
            InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/#{token}")))
            Cask::CaskLoader.load(token).pin
          end
          allow(Homebrew::Cleanup).to receive(:periodic_clean!)
          allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
          allow(Homebrew.messages).to receive(:display_messages)
        end

        after { %w[local-caffeine local-transmission-zip].each { |token| Cask::CaskLoader.load(token).unpin } }

        it "lists pinned versions once" do
          expect { described_class.new(["--cask", *flags]).run }
            .to output(<<~EOS).to_stdout.and not_to_output(/Not upgrading.*pinned/).to_stderr
              ==> 2 Pinned packages not upgraded
              local-caffeine          1.2.2
              local-transmission-zip  2.60
            EOS
        end
      end

      context "with a named pinned cask and flags #{flags.inspect}" do
        before do
          InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))
          Cask::CaskLoader.load("local-caffeine").pin
        end

        after { Cask::CaskLoader.load("local-caffeine").unpin }

        it "lists its version" do
          expect { described_class.new(["--cask", "local-caffeine", *flags]).run }
            .to output("Error: Not upgrading 1 pinned package:\n").to_stderr
            .and output(<<~EOS).to_stdout
              ==> 1 Pinned package not upgraded
              local-caffeine 1.2.2
            EOS
        end
      end
    end
  end

  context "with pinned dependents" do
    let!(:test_cmd) { described_class.new(["--formula", "--dry-run"]) }

    before do
      pinned = formula("pinnedball", url: "https://brew.sh/pinnedball-2.0")
      install_formula_version "pinnedball", "1.0"
      allow(test_cmd).to receive(:formulae_upgrade_context).and_return(
        Homebrew::Cmd::UpgradeCmd::FormulaeUpgradeContext.new(
          formulae_to_install: [],
          formulae_installer:  [],
          dependants:          Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [pinned], skipped: []),
        ),
      )
      allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
    end

    it "lists them only in the final summary" do
      expect { test_cmd.run }
        .to output("==> 1 Pinned package not upgraded\npinnedball 1.0\n").to_stdout
        .and not_to_output(/Not upgrading.*pinned/).to_stderr
    end
  end

  def show_upgrade_summaries(*packages)
    cmd.show_final_upgrade_summary(dry_run: true)
    packages.each { |name| Homebrew.messages.package_installed(name, 0.0) }
    yield if block_given?
    cmd.show_final_upgrade_summary
  end

  context "with a short upgrade" do
    before do
      cmd.final_upgrade_summary.pinned_formulae << version_change("pinnedball", "1.0")
      cmd.final_upgrade_summary.deprecated << "pinnedball"
    end

    it "does not repeat unchanged summary sections" do
      expect do
        show_upgrade_summaries("testball") do
          cmd.final_upgrade_summary.version_changes << version_change("testball", "0.1", "0.2")
        end
      end.to output(<<~EOS).to_stdout
        ==> 1 Pinned package not upgraded
        pinnedball 1.0
        ==> 1 Deprecated or disabled package
        pinnedball (deprecated)
      EOS
    end
  end

  context "with two package changes" do
    before do
      cmd.final_upgrade_summary.pinned_formulae << version_change("pinnedball", "1.0")
      cmd.final_upgrade_summary.pinned_casks << version_change("pinned-cask", "2.0")
      cmd.final_upgrade_summary.deprecated << "pinnedball"
    end

    it "repeats unchanged summary sections" do
      expect do
        show_upgrade_summaries("installed-dependency", "reinstalled-dependent")
      end.to output(<<~EOS * 2).to_stdout
        ==> 2 Pinned packages not upgraded
        pinnedball   1.0
        pinned-cask  2.0
        ==> 1 Deprecated or disabled package
        pinnedball (deprecated)
      EOS
    end
  end

  test_each([0, 1]) do |package_count|
    context "with #{package_count} completed package changes" do
      let(:test_cmd) { described_class.new([]) }

      before do
        test_cmd.final_upgrade_summary.version_changes.push(version_change("testball", "0.1", "0.2"),
                                                            version_change("secondball", "1.0", "2.0"))
      end

      it "omits upgrade summaries" do
        expect do
          test_cmd.show_final_upgrade_summary(dry_run: true)
          package_count.times { Homebrew.messages.package_installed("testball", 0.0) }
          test_cmd.show_final_upgrade_summary
        end.not_to output.to_stdout
      end
    end
  end

  context "with pinned dependencies" do
    before { setup_pinned_dependency_upgrade }

    after { Formula["pinned-dep"].unpin if Formula["pinned-dep"].pinned? }

    it "omits blocked formula upgrades from the dry-run summary", :aggregate_failures do
      expect { described_class.new(["--dry-run", "--yes", "--formula"]).run }
        .to not_to_output(/Pinned package|needs-pinned-dep/).to_stdout
        .and output(/You must `brew unpin pinned-dep` as installing needs-pinned-dep requires the latest version/)
        .to_stderr

      expect(Homebrew).to have_failed
    end

    it "lists the pinned formula next to a pinned cask", :cask do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))
      Cask::CaskLoader.load("local-caffeine").pin

      expect { described_class.new(["--dry-run"]).run }
        .to output(/You must `brew unpin pinned-dep`/).to_stderr
        .and output(<<~EOS).to_stdout
          ==> 2 Pinned packages not upgraded
          pinned-dep      1.0
          local-caffeine  1.2.2
        EOS
    end
  end

  context "with a pinned dependency and an unblocked formula" do
    before do
      setup_pinned_dependency_upgrade
      write_formula "unblocked", <<~RUBY
        url "https://brew.sh/unblocked-2.0"
      RUBY
      install_formula_version "unblocked", "1.0", optlinked: true
    end

    after { Formula["pinned-dep"].unpin if Formula["pinned-dep"].pinned? }

    it "requires the unpin once when upgrading" do
      download_queue = instance_double(Homebrew::DownloadQueue, enqueue: nil, fetch: nil, failed_downloads: [],
                                                                print_heading: nil, shutdown: nil)
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      allow(Homebrew::Install).to receive(:ask)
      allow(Homebrew::Upgrade).to receive_messages(upgrade_formulae: [], upgrade_dependents: [])
      stub_upgrade_cleanup

      expect { described_class.new(["--formula"]).run }
        .to output(/\A(?!.*You must.*You must).*You must `brew unpin pinned-dep`/m).to_stderr
        .and output.to_stdout
    end
  end

  context "with a pinned dependency in ask mode" do
    before { setup_pinned_dependency_upgrade }

    let(:warning) { /\A(?=.*You must `brew unpin pinned-dep`)(?!.*Not upgrading \d+ pinned package).*\z/m }

    after { Formula["pinned-dep"].unpin if Formula["pinned-dep"].pinned? }

    it "only warns about the required unpin", :aggregate_failures do
      expect { described_class.new(["--formula"]).run }
        .to not_to_output(/Pinned package|needs-pinned-dep/).to_stdout
        .and output(a_string_matching(warning)).to_stderr
      expect(Homebrew).to have_failed
    end

    it "lists pinned formulae in the plan of a cask upgrade" do
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(upgrade_download_queue)
      stub_cask_prefetch
      stub_cask_upgrade_plan
      allow(Cask::Upgrade).to receive(:upgrade_casks!).with(any_args,
                                                            hash_including(skip_prefetch: true)).and_return(true)
      allow(Homebrew::Install).to receive(:ask)
      stub_upgrade_cleanup

      expect { described_class.new([]).run }
        .to output(/\A(?!.*You must.*You must).*You must `brew unpin pinned-dep`/m).to_stderr
        .and output(<<~EOS).to_stdout
          ==> Would upgrade 1 outdated package
          codex       0.117.0 -> 0.118.0
          ==> 1 Pinned package not upgraded
          pinned-dep  1.0
        EOS
    end
  end

  it "requires one named argument with --minimum-version" do
    expect { described_class.new(["--minimum-version=1.2.3"]).run }
      .to raise_error(UsageError, /`--minimum-version` requires exactly one formula or cask argument/)
  end

  it "rejects multiple named arguments with --minimum-version" do
    expect { described_class.new(["foo", "bar", "--minimum-version=1.2.3"]).run }
      .to raise_error(UsageError, /`--minimum-version` requires exactly one formula or cask argument/)
  end

  it "upgrades a named cask installed below --minimum-version", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine")))

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3", "--dry-run"]).run }
      .to output(/local-caffeine 1\.2\.2 -> 1\.2\.3/).to_stdout
  end

  it "does not upgrade a named cask installed at --minimum-version", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))

    expect { described_class.new(["--cask", "local-caffeine", "--minimum-version=1.2.3", "--dry-run"]).run }
      .to not_to_output(/Would upgrade/).to_stdout
      .and output(/Not upgrading local-caffeine, the installed version is not below the minimum version 1\.2\.3/)
      .to_stderr
  end

  context "with unavailable names" do
    let(:test_cmd) { described_class.new(["testball", "nonexistent"]) }

    before do
      error = FormulaOrCaskUnavailableError.new("nonexistent")
      formula = instance_double(Formula, full_name: "testball")

      allow(test_cmd.args.named).to receive(:present?).and_return(true)
      stub_resolved_items(test_cmd, [formula, error])

      allow(test_cmd).to receive_messages(upgrade_outdated_formulae!: true, upgrade_outdated_casks!: false)
    end

    it "reports them via ofail and continues upgrading", :aggregate_failures do
      expect { test_cmd.run }.to output(/nonexistent/).to_stderr

      expect(Homebrew).to have_failed
    end
  end

  it "catches cask upgrade errors and sets Homebrew.failed", :aggregate_failures do
    allow(Cask::Upgrade).to receive(:upgrade_casks!).and_raise(Cask::CaskError.new("test cask error"))

    cmd = described_class.new(["--cask"])
    expect { cmd.upgrade_outdated_casks!([]) }
      .to output(/test cask error/).to_stderr

    expect(Homebrew).to have_failed
  end

  context "with a named self-updated cask" do
    let!(:cask) { Cask::CaskLoader.load("auto-updates") }

    before do
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("outdated/auto-updates")))
      stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.61", bundle_version: "2061")
    end

    it "records the cask after the dry run", :aggregate_failures, :cask do
      expect(Homebrew::Install).not_to receive(:enqueue_cask_installers)
      expect { described_class.new(["--cask", "--dry-run", cask.token]).run }.not_to change(cask, :installed_version)
      expect { described_class.new(["--cask", "--yes", cask.token]).run }
        .to change(cask, :installed_version).from("2.57").to("2.61")
    end
  end

  context "when prefetch finds no outdated casks" do
    let!(:test_cmd) { described_class.new(["--cask", "--yes"]) }

    before do
      download_queue = instance_double(
        Homebrew::DownloadQueue,
        fetch:            nil,
        failed_downloads: [],
        shutdown:         nil,
        print_heading:    nil,
      )

      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    end

    it "does not rescan casks" do
      expect(Cask::Upgrade).to receive(:outdated_casks).once.and_return([])
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)
      allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
      allow(Homebrew.messages).to receive(:display_messages)

      test_cmd.run
    end
  end

  it "does not ask again when upgrading discovered outdated casks", :aggregate_failures do
    cmd = described_class.new(["--cask"])

    expect(Homebrew::Install).not_to receive(:ask_casks)
    expect(Cask::Upgrade).to receive(:upgrade_casks!).and_return(true)

    cmd.upgrade_outdated_casks!([])
  end

  context "with --no-quit" do
    let!(:test_cmd) { described_class.new(["--cask", "--no-quit"]) }

    it "passes the flag to cask upgrades", :aggregate_failures do
      expect(Cask::Upgrade).to receive(:upgrade_casks!) do |*_, **kwargs|
        expect(kwargs[:quit]).to be(false)
        true
      end

      test_cmd.upgrade_outdated_casks!([])
    end
  end

  it "passes HOMEBREW_NO_UPGRADE_QUIT_CASKS to cask upgrades", :aggregate_failures do
    ENV["HOMEBREW_NO_UPGRADE_QUIT_CASKS"] = "1"
    cmd = described_class.new(["--cask"])
    expect(Cask::Upgrade).to receive(:upgrade_casks!).with(any_args, hash_including(quit: false)).and_return(true)
    cmd.upgrade_outdated_casks!([])
  end

  def upgrade_download_queue
    instance_double(Homebrew::DownloadQueue, fetch: nil, failed_downloads: [], shutdown: nil,
                                     print_heading: nil)
  end

  def expect_named_upgrade(cmd, item)
    stub_resolved_items(cmd, [item])
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    expect_upgrade_download_queue
  end

  def expect_upgrade_download_queue
    queue = upgrade_download_queue
    expect(Homebrew::DownloadQueue).to receive(:new).and_return(queue)
    queue
  end

  def expect_upgrade_downloads(download_queue, packages)
    ["Fetching downloads for: #{packages}", "Fetching dependency downloads"].each do |heading|
      expect(download_queue).to receive(:fetch).with(heading:).ordered
    end
  end

  def stub_upgrade_cleanup(install: false)
    allow(Homebrew::Cleanup).to receive(:install_clean!) if install
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
    allow(Homebrew.messages).to receive(:display_messages)
  end

  def outdated_cask(token = "codex", installed_version: "0.117.0", version: "0.118.0")
    instance_double(
      Cask::Cask,
      manual_installer?: false,
      full_name:         token,
      installed_version:,
      token:,
      version:,
    )
  end

  def deno_upgrade = version_change("deno", "2.7.10", "2.7.11")

  def prefetch_deno(names, upgrades)
    names&.replace(["deno"])
    upgrades&.replace([deno_upgrade])
  end

  def stub_deno_upgrade_plan(cmd, *dependencies)
    allow(cmd).to receive(:upgrade_outdated_formulae!).with([], hash_including(dry_run: true)) do
      cmd.final_upgrade_summary.version_changes.push(deno_upgrade, *dependencies)
      cmd.final_upgrade_summary.dependent_version_changes.concat(dependencies)
      true
    end
  end

  def stub_deno_prefetch(cmd, &block)
    allow(cmd).to receive(:upgrade_outdated_formulae!).with([], hash_including(use_prefetched: true)).and_return(true)
    allow(cmd).to receive(:upgrade_outdated_formulae!)
      .with([], hash_including(prefetch_only: true, show_upgrade_summary: false)) do |_, **options|
        if block
          yield(options)
        else
          prefetch_deno(options[:prefetch_names], options[:prefetch_upgrades])
        end
        true
      end
  end

  def stub_cask_upgrade_plan
    allow(Cask::Upgrade).to receive(:upgrade_casks!).with(any_args, hash_including(dry_run: true)) do |*_, **options|
      options[:summary_upgrades] << version_change("codex", "0.117.0", "0.118.0")
      true
    end
  end

  def stub_cask_prefetch
    cask = outdated_cask
    installer = Cask::Installer.allocate
    allow(installer).to receive_messages(cask:, check_requirements: nil, enqueue_downloads: nil,
                                         enqueue_dependency_downloads: nil)
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([cask])
    allow(Cask::Installer).to receive(:new).and_return(installer)
  end

  def expect_cask_prefetch(cmd, cask, upgrade, installer: nil, error: nil)
    expect(cmd).to receive(:prefetch_outdated_casks!) do |casks, **options|
      expect(casks).to eq([cask]) if installer
      options.fetch(:prefetch_names).replace(["codex"]) if installer
      options.fetch(:prefetch_upgrades).replace([upgrade])
      options.fetch(:prefetch_casks).replace([cask])
      options.fetch(:prefetch_installers).replace([installer]) if installer
      options.fetch(:prefetch_errors) << error if error
      true
    end
  end

  def expect_prefetched_cask_upgrade(cmd, casks, installers: [], errors: [], ordered: false)
    expectation = receive(:upgrade_outdated_casks!)
                  .with(
                    casks,
                    skip_prefetch:              true,
                    show_upgrade_summary:       false,
                    download_queue:             nil,
                    prefetched_cask_errors:     errors,
                    prefetched_cask_installers: installers,
                  )
    expectation.ordered if ordered
    expect(cmd).to expectation.and_return(true)
  end

  def expect_prefetched_formula_upgrade(cmd, formulae)
    expect(cmd).to receive(:upgrade_outdated_formulae!)
      .with(formulae, use_prefetched: true, show_upgrade_summary: false)
      .ordered
      .and_return(true)
  end

  def expect_upgrade_prefetch(cmd, formulae, download_queue, casks: false)
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(cmd).to receive(:upgrade_outdated_formulae!)
      .with(
        formulae,
        prefetch_only:        true,
        download_queue:,
        prefetch_names:       [],
        prefetch_upgrades:    [],
        show_upgrade_summary: false,
      )
      .ordered
      .and_return(true)
    if casks
      expect(cmd).to receive(:prefetch_outdated_casks!)
        .with([], download_queue:, prefetch_names: [], prefetch_upgrades: [], prefetch_casks: [],
                  prefetch_installers: [], prefetch_errors: [])
        .ordered
        .and_return(true)
    end
    expect(download_queue).to receive(:fetch).ordered
    expect_prefetched_formula_upgrade(cmd, formulae)
  end

  def expect_cask_upgrade_plan(cmd, outdated:)
    expect(cmd).to receive(:upgrade_outdated_casks!)
      .with([], dry_run: true, skip_prefetch: false, show_upgrade_summary: false, download_queue: nil)
      .ordered
      .and_return(outdated)
  end

  def expect_formula_upgrade_plan(cmd, formulae)
    allow(cmd).to receive(:show_final_upgrade_summary).and_call_original
    expect(cmd).to receive(:upgrade_outdated_formulae!)
      .with(formulae, dry_run: true, show_upgrade_summary: false)
      .ordered do
        cmd.final_upgrade_summary.version_changes << version_change("testball", "0.1", "0.2")
        true
      end
  end

  def expect_upgrade_prompt(cmd)
    expect(cmd).to receive(:show_final_upgrade_summary).with(dry_run: true, show_upgrade_summary: true).ordered
    expect(Homebrew::Install).to receive(:ask).with(action: "upgrade").ordered
  end

  # upgrades with asking for user prompts
  def expect_planned_upgrade(cmd, formulae, prompt: true, casks: false)
    download_queue = upgrade_download_queue
    expect_formula_upgrade_plan(cmd, formulae)
    expect_cask_upgrade_plan(cmd, outdated: true) if casks
    if prompt
      expect_upgrade_prompt(cmd)
    else
      expect(Homebrew::Install).not_to receive(:ask)
    end
    expect(Cask::Upgrade).not_to receive(:show_upgrade_summary) if casks
    expect_upgrade_prefetch(cmd, formulae, download_queue, casks:)
    expect_prefetched_cask_upgrade(cmd, [], ordered: true) if casks
  end

  context "when upgrading formulae and casks" do
    let(:finish_installation) do
      receive(:finish_installation).with(formulae: [], casks: [], dry_run: false, display_times: false).ordered
    end

    it "prints formula and cask ask plans before upgrading", :aggregate_failures do
      expect_planned_upgrade(cmd, [], casks: true)
      expect(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!).with(dry_run: false).ordered
      expect(Homebrew::Install).to finish_installation
      expect(cmd).to receive(:show_final_upgrade_summary).with(no_args).ordered
      cmd.run
    end
  end

  def expect_no_upgrades(cmd)
    expect(Homebrew::Install).not_to receive(:ask)
    expect(cmd).to receive(:upgrade_outdated_formulae!)
      .with([], use_prefetched: false, show_upgrade_summary: false)
      .ordered
      .and_return(false)
    expect(cmd).to receive(:upgrade_outdated_casks!)
      .with([], skip_prefetch: false, show_upgrade_summary: false, download_queue: nil)
      .ordered
      .and_return(false)
    stub_upgrade_cleanup
  end

  context "with nothing to upgrade" do
    let(:empty_plan) do
      receive(:upgrade_outdated_formulae!).with([], dry_run: true, show_upgrade_summary: false)
                                          .ordered
                                          .and_return(false)
    end

    it "does not ask for confirmation" do
      expect(cmd).to empty_plan
      expect_cask_upgrade_plan(cmd, outdated: false)
      expect_no_upgrades(cmd)
      cmd.run
    end
  end

  it "does not prompt for confirmation in dry-run mode", :aggregate_failures do
    cmd = described_class.new(["--dry-run"])
    expect_no_upgrades(cmd)
    cmd.run
  end

  it "does not ask before upgrading only explicitly named formulae" do
    expect(Homebrew::Install.ask_prompt_needed?(
             planned_names:   ["testball"],
             requested_names: ["testball"],
           )).to be(false)
  end

  test_each_hash({
    "testball"    => "",
    "oldtestball" => "==> Would upgrade 1 requested outdated package\ntestball 0.1 -> 0.2\n",
  }) do |requested_name, expected_summary|
    context "with requested name #{requested_name}" do
      let(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.2") }

      before { stub_upgrade_cleanup }

      it "only shows the upgrade plan when prompting" do
        cmd = described_class.new([requested_name])
        stub_resolved_items(cmd, [test_formula])
        expect_planned_upgrade(cmd, [test_formula], prompt: requested_name != "testball")
        expect { cmd.run }.to output(expected_summary).to_stdout
      end
    end
  end

  def stub_old_keg(formula)
    old_keg = HOMEBREW_CELLAR/formula.name/"0.1"
    old_keg.mkpath
    allow(formula).to receive_messages(optlinked?: true, opt_prefix: old_keg)
  end

  def outdated_formula(name)
    outdated = formula(name, url: "https://brew.sh/#{name}-0.2")
    stub_old_keg(outdated)
    outdated
  end

  def stub_upgrade_context(cmd, *installers, dependants: [])
    context = Homebrew::Cmd::UpgradeCmd::FormulaeUpgradeContext.new(
      formulae_to_install: installers.map(&:formula),
      formulae_installer:  installers,
      dependants:          Homebrew::Upgrade::Dependents.new(upgradeable: dependants, pinned: [], skipped: []),
    )
    allow(cmd).to receive(:formulae_upgrade_context).and_return(context)
  end

  def show_dry_run_plan(command)
    command.upgrade_outdated_formulae!([])
    command.show_final_upgrade_summary
  end

  context "with a mix of bottles and source builds" do
    let!(:test_cmd) { described_class.new(["--dry-run"]) }

    before do
      formula = outdated_formula("testball")
      bottled_dependency = formula("bottled-dependency", url: "https://brew.sh/bottled-dependency-1.0")
      source_dependency = formula("source-dependency", url: "https://brew.sh/source-dependency-1.0")
      allow(formula).to receive(:bottle).and_return(instance_double(Bottle, fetch_tab: nil, bottle_size: 500))
      allow(bottled_dependency).to receive(:bottle).and_return(instance_double(Bottle, compatible_locations?: true))
      installer = FormulaInstaller.new(formula)
      allow(installer).to receive_messages(
        pour_bottle?:         true,
        compute_dependencies: [bottled_dependency, source_dependency].map do |dependency|
          instance_double(Dependency, to_formula: dependency)
        end,
      )
      stub_upgrade_context(test_cmd, installer)
    end

    it "lists bottle sizes and source builds in the dry-run plan" do
      expect { show_dry_run_plan(test_cmd) }.to output(<<~EOS).to_stdout
        ==> Would install 2 dependencies:
        bottled-dependency  1.0
        source-dependency   1.0         (from source)
        ==> Would upgrade 1 outdated package
        testball            0.1 -> 0.2  (500B)
      EOS
    end
  end

  context "with dependencies of the upgraded formulae" do
    let!(:test_cmd) { described_class.new([]) }

    before do
      upgraded_with_testball = outdated_formula("otherball")
      fresh_dependency = formula("fresh-dependency", url: "https://brew.sh/fresh-dependency-1.0")
      installed_dependency = formula("installed-dependency", url: "https://brew.sh/installed-dependency-2.0")
      install_formula_version "installed-dependency", "1.0", optlinked: true
      installer = FormulaInstaller.new(outdated_formula("testball"))
      allow(installer).to receive(:compute_dependencies)
        .and_return([fresh_dependency, installed_dependency, upgraded_with_testball].map do |dependency|
          instance_double(Dependency, to_formula: dependency)
        end)
      stub_upgrade_context(test_cmd, installer, FormulaInstaller.new(upgraded_with_testball))
      allow(Homebrew::Install).to receive(:fetch_formulae) { |installers| installers }
      allow(Homebrew::Install).to receive(:install_formula) do |formula_installer, **|
        FormulaInstaller.installed.merge(formula_installer.compute_dependencies.map(&:to_formula))
        Homebrew.messages.package_installed(formula_installer.formula.name, 0.0)
      end
      allow(Homebrew::Upgrade).to receive(:upgrade_dependents) do |*, dependency_summary:, **|
        dependency_summary.fetch(:install) << VersionChange.new(name: "dependant-dependency", new_version: "1.0")
        []
      end
    end

    it "lists them in the summary after the upgrade" do
      expect do
        test_cmd.upgrade_outdated_formulae!([])
        test_cmd.show_final_upgrade_summary
      end.to output(<<~EOS).to_stdout
        ==> Installed 2 dependencies
        fresh-dependency      1.0         (from source)
        dependant-dependency  1.0
        ==> Upgraded 1 dependency
        installed-dependency  1.0 -> 2.0  (from source)
        ==> Upgraded 2 outdated packages
        testball              0.1 -> 0.2  (from source)
        otherball             0.1 -> 0.2  (from source)
      EOS
    end
  end

  context "when dependencies cannot be computed" do
    let(:installer) { FormulaInstaller.new(outdated_formula("testball")) }

    before { allow(installer).to receive(:compute_dependencies).and_raise(UnsatisfiedRequirements.new([])) }

    test_each([[[], ""], [["testball"], "requested "]]) do |named, prefix|
      it "keeps the dry-run plan with names #{named.inspect}" do
        cmd = described_class.new(["--dry-run", *named])
        stub_upgrade_context(cmd, installer)
        expect { show_dry_run_plan(cmd) }
          .to output("==> Would upgrade 1 #{prefix}outdated package\ntestball 0.1 -> 0.2\n").to_stdout
          .and output("Error: testball: Unsatisfied requirements failed this build.\n").to_stderr
      end
    end
  end

  context "with a dry run of a source build" do
    subject(:test_cmd) { described_class.new(["--dry-run", "--build-from-source", "testball"]) }

    let(:test_formula) { Formula["testball"] }

    let(:bottle) { instance_double(Bottle) }

    before do
      write_formula "testball", <<~RUBY
        url "https://brew.sh/testball-0.2"
      RUBY

      test_cmd
      test_formula
      bottle
      keg = instance_double(Keg, version: PkgVersion.parse("0.1"), disk_usage: 1000)

      allow(test_formula).to receive_messages(optlinked?: true, opt_prefix: HOMEBREW_PREFIX/"opt/testball", bottle:)
      allow(Keg).to receive(:new).with(HOMEBREW_PREFIX/"opt/testball").and_return(keg)
    end

    it "omits formula download sizes from the upgrade summary", :aggregate_failures do
      expect(bottle).not_to receive(:fetch_tab)

      expect(test_cmd.formula_version_changes([test_formula], include_sizes: true))
        .to eq([version_change("testball", "0.1", "0.2")])
    end
  end

  context "with two installed formulae" do
    subject(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.2") }

    let(:other_formula) { formula("otherball", url: "https://brew.sh/otherball-0.2") }

    let(:installers) { [test_formula, other_formula].map { |f| FormulaInstaller.new(f) } }

    before do
      allow(Homebrew::Install).to receive(:print_dry_run_dependencies)
      allow(test_formula).to receive(:latest_version_installed?).and_return(true)
      allow(other_formula).to receive(:latest_version_installed?).and_return(true)
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
    end

    it "prints dry-run cleanup output from one run", :aggregate_failures do
      expect(Homebrew::Cleanup).to receive(:dry_run_output)
        .with(formulae: [test_formula, other_formula])
        .and_return("Would remove: #{HOMEBREW_CELLAR}/testball/0.1 (1KB)\n")
      expect { Homebrew::Upgrade.upgrade_formulae(installers, dry_run: true) }.to output(<<~EOS).to_stdout
        ==> Would `brew cleanup`
        Would remove: #{HOMEBREW_CELLAR}/testball/0.1 (1KB)
      EOS
    end
  end

  context "with dependencies in the final summary" do
    let(:upgraded_formulae) do
      formula = formula("yt-dlp", url: "https://brew.sh/yt-dlp-2026.3.17_2.tar.gz")
      dependency_formula = formula("python@3.14", url: "https://brew.sh/python@3.14-3.14.5.tar.gz")
      formula_installer = FormulaInstaller.new(formula)

      allow(formula_installer).to receive(:compute_dependencies)
        .and_return([instance_double(Dependency, to_formula: dependency_formula)])
      allow(Homebrew::Cleanup).to receive(:install_formula_clean!)

      Homebrew::Upgrade.upgrade_formulae(
        [formula_installer],
        dry_run:            true,
        skip_formula_names: [dependency_formula.full_name],
      )
    end

    it "omits those dry-run dependencies" do
      expect { upgraded_formulae }.not_to output.to_stdout
    end
  end

  context "with dependents in the final summary" do
    let(:upgraded_dependents) do
      formula = formula("sqlite", url: "https://brew.sh/sqlite-3.53.1.tar.gz")
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependent], pinned: [], skipped: [])

      Homebrew::Upgrade.upgrade_dependents(
        dependants,
        [formula],
        flags:              [],
        dry_run:            true,
        skip_formula_names: [dependent.full_name],
      )
    end

    it "omits those dry-run dependents" do
      expect { upgraded_dependents }.not_to output.to_stdout
    end
  end

  context "with dependent formula upgrades" do
    let!(:test_formula) { formula("sqlite", url: "https://brew.sh/sqlite-3.53.2.tar.gz") }

    let!(:dependants) do
      Homebrew::Upgrade::Dependents.new(
        upgradeable: [
          formula("gh", url: "https://brew.sh/gh-2.95.0.tar.gz"),
          formula("visual-studio-code", url: "https://brew.sh/visual-studio-code-1.125.1.tar.gz"),
        ],
        pinned:      [],
        skipped:     [],
      )
    end

    it "aligns the summaries" do
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      expect do
        Homebrew::Upgrade.upgrade_dependents(dependants, [test_formula], flags: [], dry_run: true)
      end.to output(<<~EOS).to_stdout
        ==> Would upgrade 2 dependents of upgraded formula:
        gh                  2.95.0
        visual-studio-code  1.125.1
      EOS
    end
  end

  context "when runtime dependencies are satisfied" do
    let!(:test_formula) { formula("sqlite", url: "https://brew.sh/sqlite-3.53.2.tar.gz") }

    let!(:dependants) { Homebrew::Upgrade::Dependents.new(upgradeable: [dependent], pinned: [], skipped: []) }

    it "does not claim to upgrade dependents" do
      allow(Homebrew::Upgrade).to receive(:formula_installers).and_return([])
      allow(FormulaInstaller).to receive(:installed).and_return([])

      expect do
        Homebrew::Upgrade.upgrade_dependents(dependants, [test_formula], flags: [])
      end.not_to output(/Upgrading.*python@3\.14/m).to_stdout
    end
  end

  it "does not print aggregate package sizes" do
    cmd = described_class.new(["--dry-run"])
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      version_changes:           [version_change("testball", "0.1", "0.2", size: "500B")],
      dependent_version_changes: [version_change("codex", "1.0", "2.0")],
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> Would upgrade 2 outdated packages
      testball  0.1 -> 0.2  (500B)
      codex     1.0 -> 2.0
    EOS
  end

  it "separates requested upgrades from dependent upgrades" do
    cmd = described_class.new(["--dry-run", "z3"])
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      version_changes:           [version_change("z3", "4.16.0", "5.1.0")],
      dependent_version_changes: [version_change("llvm", "22.1.8", "22.1.8_2"),
                                  version_change("rust", "1.97.1", "1.98.0")],
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> Would upgrade 1 requested outdated package
      z3    4.16.0 -> 5.1.0
      ==> Would upgrade 2 dependents
      llvm  22.1.8 -> 22.1.8_2
      rust  1.97.1 -> 1.98.0
    EOS
  end

  it "deduplicates combined upgrade summaries while preserving package order" do
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      version_changes:           [
        version_change("openssl@3", "3.6.4", "3.6.5"),
        version_change("openssl@4", "4.0.2", "4.0.3"),
        version_change("openssl@3", "3.6.4", "3.6.5"),
      ],
      dependent_version_changes: [
        deno_upgrade,
        version_change("openssl@3", "3.6.4", "3.6.5"),
        deno_upgrade,
        version_change("openssl@4", "4.0.2", "4.0.3"),
      ],
    )

    expect(summary.all_version_changes).to eq([
      version_change("openssl@3", "3.6.4", "3.6.5"),
      version_change("openssl@4", "4.0.2", "4.0.3"),
      deno_upgrade,
    ])
  end

  it "deduplicates the execution upgrade summary" do
    expect do
      Cask::Upgrade.show_upgrade_summary([
        version_change("testball", "0.1", "0.2"),
        version_change("testball", "0.1", "0.2"),
        version_change("codex", "1.0", "2.0"),
      ])
    end.to output(<<~EOS).to_stdout
      ==> Upgrading 2 outdated packages:
      testball  0.1 -> 0.2
      codex     1.0 -> 2.0
    EOS
  end

  context "with --dry-run and --yes" do
    let(:cmd) { described_class.new(["--dry-run", "--yes"]) }

    let(:formula_upgrade) do
      receive(:upgrade_outdated_formulae!).with([], use_prefetched: false, show_upgrade_summary: false)
                                          .and_return(true)
    end

    let(:cask_upgrade) do
      receive(:upgrade_outdated_casks!)
        .with([], skip_prefetch: false, show_upgrade_summary: false, download_queue: nil)
        .and_return(true)
    end

    before { stub_upgrade_cleanup }

    it "uses the final summary for dry-run upgrade lists", :aggregate_failures do
      expect(cmd).to formula_upgrade
      expect(cmd).to cask_upgrade
      cmd.run
    end
  end

  context "with --yes" do
    let(:cmd) { described_class.new(["-y"]) }

    let(:download_queue) { upgrade_download_queue }

    before do
      stub_cask_prefetch
      stub_deno_prefetch(cmd)
      allow(Cask::Upgrade).to receive(:upgrade_casks!)
        .with(any_args, hash_including(skip_prefetch: true, show_upgrade_summary: false))
        .and_return(true)
      stub_upgrade_cleanup
    end

    it "fetches combined downloads without a prefetch summary", :aggregate_failures do
      expect(Homebrew::DownloadQueue).to receive(:new).once.and_return(download_queue)
      expect_upgrade_downloads(download_queue, "deno and codex")
      expect { cmd.run }.not_to output.to_stdout
    end
  end

  context "with a named formula-only upgrade" do
    let(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.2") }

    let(:cmd) { described_class.new(["--formula", "testball", "--yes"]) }

    let(:formula_upgrade) do
      receive(:upgrade_outdated_formulae!).with([test_formula], anything) do |_, **options|
        if options[:prefetch_only]
          options[:prefetch_names]&.replace(["testball"])
          options[:prefetch_upgrades]&.replace([version_change("testball", "0.1", "0.2")])
        end
        true
      end.twice
    end

    before { stub_upgrade_cleanup(install: true) }

    it "prefetches before installing", :aggregate_failures do
      download_queue = expect_named_upgrade(cmd, test_formula)
      expect(cmd).to formula_upgrade
      expect(cmd).not_to receive(:prefetch_outdated_casks!)
      expect(download_queue).to receive(:fetch).with(heading: "Fetching downloads for: testball")
      cmd.run
    end
  end

  context "with a named cask-only upgrade" do
    let(:cask) { Cask::Cask.new("codex") }

    let(:installer) { Cask::Installer.allocate }

    let(:cmd) { described_class.new(["--cask", "codex", "--yes"]) }

    before do
      allow(installer).to receive(:enqueue_dependency_downloads)
      stub_upgrade_cleanup(install: true)
    end

    it "prefetches before installing", :aggregate_failures do
      expect(cmd).not_to receive(:upgrade_outdated_formulae!)
      expect_cask_prefetch(cmd, cask, version_change("codex", "1.0", "2.0"), installer:)
      expect_upgrade_downloads(expect_named_upgrade(cmd, cask), "codex")
      expect_prefetched_cask_upgrade(cmd, [cask], installers: [installer])
      cmd.run
    end
  end

  context "with newly discovered dependants" do
    subject(:primary_installer) { FormulaInstaller.new(formula("primary", url: "https://brew.sh/primary-2.0")) }

    let(:dependant_installer) { FormulaInstaller.new(formula("dependant", url: "https://brew.sh/dependant-2.0")) }

    let(:download_queue) { instance_double(Homebrew::DownloadQueue) }

    let(:cmd) { described_class.new(["--yes"]) }

    let(:dependency_check) do
      receive(:dependent_formula_installers)
        .with(have_attributes(upgradeable: [dependant_installer.formula]),
              [primary_installer.formula], hash_excluding(:defer_caveats))
        .and_return([dependant_installer])
    end

    let(:enqueue) do
      receive(:enqueue_formulae)
        .with([primary_installer, dependant_installer], download_queue:)
        .and_return([primary_installer, dependant_installer])
    end

    before { stub_upgrade_context(cmd, primary_installer, dependants: [dependant_installer.formula]) }

    it "prefetches them with the primary formula", :aggregate_failures do
      prefetch_names = []
      expect(Homebrew::Upgrade).to dependency_check
      expect(Homebrew::Install).to enqueue
      expect([
        cmd.upgrade_outdated_formulae!([], prefetch_only: true, download_queue:, prefetch_names:,
                                           prefetch_upgrades: []),
        prefetch_names,
      ]).to eq([true, %w[primary dependant]])
    end
  end

  context "with a shared download queue" do
    let!(:download_queue) { upgrade_download_queue }

    before do
      stub_cask_prefetch

      stub_deno_upgrade_plan(cmd)
      stub_deno_prefetch(cmd)
      stub_cask_upgrade_plan
      allow(Cask::Upgrade).to receive(:upgrade_casks!).with(any_args,
                                                            hash_including(skip_prefetch: true)).and_return(true)
      stub_upgrade_cleanup
    end

    it "asks before fetching formulae and casks", :aggregate_failures do
      expect(Homebrew::Install).to receive(:ask).with(action: "upgrade").ordered
      expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
      expect(Homebrew::Install).to receive(:enqueue_cask_installers).ordered.and_return([])
      expect(download_queue).to receive(:fetch).ordered

      cmd.run
    end
  end

  context "with duplicate downloads" do
    let(:sequence) { [] }

    before do
      download_queue = expect_upgrade_download_queue

      allow(download_queue).to receive(:print_heading) { |heading| sequence << heading }
      stub_deno_upgrade_plan(cmd, version_change("openssl@3", "3.6.4", "3.6.5"),
                             version_change("openssl@4", "4.0.2", "4.0.3"))
      stub_deno_prefetch(cmd) do |options|
        sequence << "prefetch"
        options[:prefetch_names]&.replace(%w[deno openssl@3 openssl@4])
      end
      allow(cmd).to receive_messages(upgrade_outdated_casks!: false, prefetch_outdated_casks!: false)
      stub_upgrade_cleanup
    end

    it "heads each download once before prefetching", :aggregate_failures do
      allow(Homebrew::Install).to receive(:ask)

      cmd.run

      expect(sequence).to eq(["Fetching downloads for: deno, openssl@3 and openssl@4", "prefetch"])
    end
  end

  context "with prefetched compatible casks" do
    let!(:test_cmd) { described_class.new(["--yes"]) }

    let!(:download_queue) { upgrade_download_queue }

    let!(:cask) { instance_double(Cask::Cask) }

    let!(:cask_error) { Cask::CaskError.new("bad-cask: This cask requires Linux.") }

    before do
      allow(test_cmd).to receive(:upgrade_outdated_formulae!) do |_, prefetch_only: false, **|
        prefetch_only
      end
    end

    it "uses them and carries requirement errors into upgrade", :aggregate_failures do
      expect(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      expect_cask_prefetch(test_cmd, cask, version_change("codex", "0.117.0", "0.118.0"), error: cask_error)
      expect_prefetched_cask_upgrade(test_cmd, [cask], errors: [cask_error])
      stub_upgrade_cleanup

      test_cmd.run
    end
  end

  def stub_cask_installer(cask)
    installer = Cask::Installer.allocate
    allow(installer).to receive_messages(check_requirements: nil, cask:)
    allow(Cask::Installer).to receive(:new).with(cask, any_args).and_return(installer)
    installer
  end

  def expect_cask_enqueue(cmd, **options)
    expect(cmd.prefetch_outdated_casks!([], download_queue: instance_double(Homebrew::DownloadQueue), **options))
      .to be(true)
  end

  context "with incompatible casks" do
    subject(:cmd) { described_class.new(["--yes"]) }

    let(:incompatible_cask) { outdated_cask("bad-cask", installed_version: "1.0", version: "2.0") }

    let(:compatible_cask) { outdated_cask }

    let(:compatible_installer) { stub_cask_installer(compatible_cask) }

    let(:enqueue_compatible_casks) do
      receive(:enqueue_cask_installers).with([compatible_installer]).and_return([compatible_installer])
    end

    before do
      incompatible_installer = stub_cask_installer(incompatible_cask)
      compatible_installer
      allow(Cask::Upgrade).to receive(:outdated_casks).and_return([incompatible_cask, compatible_cask])
      allow(incompatible_installer).to receive(:check_requirements)
        .and_raise(Cask::CaskError, "bad-cask: This cask requires Linux.")
    end

    it "skips incompatible casks during combined prefetch", :aggregate_failures do
      prefetch_names, prefetch_upgrades, prefetch_casks, prefetch_errors = Array.new(4) { [] }
      expect(Homebrew::Install).to enqueue_compatible_casks
      expect(cmd).not_to receive(:ofail)

      expect_cask_enqueue(cmd, prefetch_names:, prefetch_upgrades:, prefetch_casks:, prefetch_errors:)
      expect([prefetch_names, prefetch_upgrades, prefetch_casks, prefetch_errors.map(&:to_s)]).to eq([
        ["codex"], [version_change("codex", "0.117.0", "0.118.0")], [compatible_cask],
        ["bad-cask: This cask requires Linux."]
      ])
    end
  end

  context "when a cask download cannot be enqueued" do
    let!(:test_cmd) { described_class.new(["--yes"]) }

    let(:cask) { outdated_cask }

    let!(:installer) { stub_cask_installer(cask) }

    it "drops the cask from the prefetch", :aggregate_failures do
      prefetch_names, prefetch_upgrades, prefetch_casks, prefetch_installers = Array.new(4) { [] }

      allow(Cask::Upgrade).to receive(:outdated_casks).and_return([cask])
      expect(Homebrew::Install).to receive(:enqueue_cask_installers).with([installer]).and_return([])

      expect_cask_enqueue(test_cmd, prefetch_names:, prefetch_upgrades:, prefetch_casks:, prefetch_installers:)
      expect([prefetch_names, prefetch_upgrades, prefetch_casks, prefetch_installers]).to all(be_empty)
    end
  end

  context "with a bottle manifest heading" do
    let!(:test_formula) do
      formula("deno", url: "https://brew.sh/deno-2.7.11.tar.gz") do
        T.bind(self, T.class_of(Formula))

        bottle do
          root_url HOMEBREW_BOTTLE_DEFAULT_DOMAIN
          sha256 cellar: :any_skip_relocation,
                 Utils::Bottles.tag.to_sym => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end
      end
    end

    let!(:download_queue) { instance_double(Homebrew::DownloadQueue, enqueue: nil, shutdown: nil) }

    before do
      allow(test_formula).to receive(:latest_formula).and_return(test_formula)
      allow(Migrator).to receive(:migrate_if_needed)
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    end

    it "passes the heading to the tab prefetch queue", :aggregate_failures do
      expect(Homebrew::DownloadQueue).not_to receive(:default)
      expect(download_queue).to receive(:fetch)
        .with(only: Resource::BottleManifest, heading: "Downloading bottle manifests", allow_failures: true)

      Homebrew::Upgrade.formula_installers([test_formula], flags: [])
    end
  end

  context "when a bottle download fails in a shared prefetch" do
    let(:failed_bottle) do
      bottle_spec = BottleSpecification.new
      bottle_spec.sha256(arm64_big_sur: "deadbeef" * 8)
      formula = formula("deno", url: "https://brew.sh/deno-2.7.11.tar.gz")
      Bottle.new(formula, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur))
    end

    it "distrusts only the formula" do
      expect(run_upgrade_with_failed_shared_prefetch(failed_bottle))
        .to eq(use_prefetched: false, skip_prefetch: true, failed_formula_fetched: false)
    end
  end

  it "only distrusts the cask half of a shared prefetch whose cask download failed" do
    expect(run_upgrade_with_failed_shared_prefetch(Cask::Download.new(Cask::Cask.new("codex"))))
      .to eq(use_prefetched: true, skip_prefetch: false, failed_formula_fetched: true)
  end

  def run_upgrade_with_failed_shared_prefetch(failed_download)
    upgraded = {}
    cmd = described_class.new([])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch:            nil,
                                                              failed_downloads: [failed_download],
                                                              print_heading:    nil,
                                                              shutdown:         nil)
    cask = outdated_cask
    installer = Cask::Installer.allocate
    failed_formula = formula("deno", url: "https://brew.sh/deno-2.7.11.tar.gz")
    FormulaInstaller.fetched << failed_formula
    allow(installer).to receive_messages(cask:, check_requirements: nil, downloader: failed_download,
                                         download_failed!: nil, download_failed?: false, enqueue_downloads: nil,
                                         enqueue_dependency_downloads: nil)

    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(cmd).to receive(:upgrade_outdated_formulae!) do |_, prefetch_only: false,
                                                              use_prefetched: false,
                                                              prefetch_names: nil,
                                                              prefetch_upgrades: nil,
                                                              dry_run: false,
                                                              **|
      if prefetch_only
        prefetch_deno(prefetch_names, prefetch_upgrades)
      elsif !dry_run
        upgraded[:use_prefetched] = use_prefetched
      end

      true
    end
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([cask])
    allow(Cask::Installer).to receive(:new).and_return(installer)
    allow(Cask::Upgrade).to receive(:upgrade_casks!) do |*_, **kwargs|
      upgraded[:skip_prefetch] = kwargs[:skip_prefetch]
      true
    end
    # Plan an upgrade in the `--ask` preview so the shared prefetch runs.
    stub_cask_upgrade_plan
    stub_upgrade_cleanup

    cmd.run
    upgraded[:failed_formula_fetched] = FormulaInstaller.fetched.include?(failed_formula)
    upgraded
  end

  context "with removed caveats in an installed caskfile" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:installer) { InstallHelper.install_with_caskfile(cask) }

    let(:installed_caskfile) { installer.metadata_subdir/"#{cask.token}.json" }

    it "has an installed JSON definition", :cask do
      expect(installed_caskfile).to exist
    end

    context "with the legacy Ruby definition only" do
      before do
        (installer.metadata_subdir/"#{cask.token}.rb").write(
          cask_path("local-caffeine").read.sub(/\nend\n\z/, <<~RUBY),
              caveats do
                discontinued
              end
            end
          RUBY
        )
        installed_caskfile.unlink

        (CoreCaskTap.instance.cask_dir/"local-caffeine.rb").unlink
        CoreCaskTap.instance.clear_cache
      end

      it "does not print removed caveats method errors for installed casks", :aggregate_failures, :cask do
        cmd = described_class.new(["--cask", "--dry-run"])
        warning = /Unexpected method 'discontinued' called during caveats on Cask local-caffeine\./
        expect { cmd.upgrade_outdated_casks!([]) }
          .to not_to_output(warning).to_stderr
      end
    end
  end

  it "prints a narrow final upgrade summary" do
    cmd = described_class.new([])
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      version_changes: [version_change("testball", "0.1", "0.2").with(from_source: true)],
      pinned_formulae: [version_change("pinnedball", "1.0")],
      pinned_casks:    [version_change("pinned-cask", "2.0")],
      deprecated:      ["oldball"],
      disabled:        ["disabledball"],
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)
    %w[testball sourceball].each { |name| Homebrew.messages.package_installed(name, 0.0) }

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> Upgraded 1 outdated package
      testball     0.1 -> 0.2  (from source)
      ==> 2 Pinned packages not upgraded
      pinnedball   1.0
      pinned-cask  2.0
      ==> 2 Deprecated or disabled packages
      oldball (deprecated)
      disabledball (disabled)
    EOS
  end

  it "omits dependencies from the summary after a single package change" do
    cmd = described_class.new([])
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      dependencies: { install: [version_change("fresh-dependency", "1.0")], upgrade: [] },
      deprecated:   ["oldball"],
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)
    Homebrew.messages.package_installed("fresh-dependency", 0.0)

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> 1 Deprecated or disabled package
      oldball (deprecated)
    EOS
  end

  it "lists the dependencies that failed upgrades installed when nothing was upgraded" do
    cmd = described_class.new([])
    dependency_names = %w[fresh-dependency other-dependency]
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      dependencies: { install: dependency_names.map { |name| version_change(name, "1.0") }, upgrade: [] },
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)
    dependency_names.each { |name| Homebrew.messages.package_installed(name, 0.0) }

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> Installed 2 dependencies
      fresh-dependency  1.0
      other-dependency  1.0
    EOS
  end

  it "marks a pinned cask that shares a name with a pinned formula" do
    cmd = described_class.new([])
    summary = Homebrew::Cmd::UpgradeCmd::FinalUpgradeSummary.new(
      pinned_formulae: [version_change("samename", "1.0")],
      pinned_casks:    [version_change("samename", "1.0")],
    )

    allow(cmd).to receive(:final_upgrade_summary).and_return(summary)

    expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
      ==> 2 Pinned packages not upgraded
      samename         1.0
      samename (cask)  1.0
    EOS
  end

  describe "the final formula upgrade summary" do
    before do
      formula = outdated_formula("testball")
      pinned = formula("pinnedball", url: "https://brew.sh/pinnedball-1.0")
      deprecated = formula("oldball", url: "https://brew.sh/oldball-1.0") do
        T.bind(self, T.class_of(Formula))
        deprecate! date: "2020-01-01", because: :unmaintained
      end
      disabled = formula("disabledball", url: "https://brew.sh/disabledball-1.0") do
        T.bind(self, T.class_of(Formula))
        disable! date: "2020-01-01", because: :unsupported
      end
      source_build = formula("sourceball", url: "https://brew.sh/sourceball-1.0")

      context = Homebrew::Cmd::UpgradeCmd::FormulaeUpgradeContext.new(
        formulae_to_install: [formula, deprecated, disabled, source_build],
        formulae_installer:  [
          FormulaInstaller.new(formula),
          FormulaInstaller.new(deprecated),
          FormulaInstaller.new(disabled),
          FormulaInstaller.new(source_build, build_from_source_formulae: [source_build.full_name]),
        ],
        dependants:          Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []),
        pinned_formulae:     [pinned],
      )

      cmd.record_formula_upgrade_summary(context)
    end

    it "records the upgrade details" do
      expect(cmd.final_upgrade_summary).to have_attributes(
        version_changes: include(version_change("testball", "0.1", "0.2").with(from_source: true),
                                 version_change("sourceball", "1.0").with(from_source: true)),
        pinned_formulae: include(version_change("pinnedball", "1.0")),
        deprecated:      include("oldball"),
        disabled:        include("disabledball"),
      )
    end
  end

  describe "formula version tracking" do
    before do
      formula = outdated_formula("testball")
      new_keg = HOMEBREW_CELLAR/"testball/0.2"
      new_keg.mkpath
      formula_installer = FormulaInstaller.new(formula)

      stub_upgrade_context(cmd, formula_installer)

      allow(Homebrew::Upgrade).to receive(:upgrade_formulae) do
        allow(formula).to receive(:opt_prefix).and_return(new_keg)
        [formula_installer]
      end
    end

    it "records versions before upgrading" do
      allow(Homebrew::Upgrade).to receive(:upgrade_dependents).and_return([])

      cmd.upgrade_outdated_formulae!([])

      expect(cmd.final_upgrade_summary.version_changes)
        .to include(version_change("testball", "0.1", "0.2").with(from_source: true))
    end
  end

  context "with failed formula upgrades" do
    before do
      successful_formula = outdated_formula("testball")
      failed_formula = formula("failball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/failball-0.2"
        deprecate! date: "2020-01-01", because: :unmaintained
      end
      successful_formula_installer = FormulaInstaller.new(successful_formula)
      failed_formula_installer = FormulaInstaller.new(failed_formula)
      stub_old_keg(failed_formula)

      stub_upgrade_context(cmd, successful_formula_installer, failed_formula_installer)

      allow(Homebrew::Upgrade).to receive_messages(upgrade_formulae:   [successful_formula_installer],
                                                   upgrade_dependents: [])

      cmd.upgrade_outdated_formulae!([])
    end

    it "omits failed version changes from the final summary" do
      expect(cmd.final_upgrade_summary).to have_attributes(
        version_changes: contain_exactly(version_change("testball", "0.1", "0.2").with(from_source: true)),
        deprecated:      contain_exactly("failball"),
      )
    end
  end

  context "with dependent upgrades" do
    before do
      formula = outdated_formula("testball")
      upgraded_dependent = outdated_formula("upgraded-dependent")
      skipped_dependent = outdated_formula("skipped-dependent")
      formula_installer = FormulaInstaller.new(formula)

      stub_upgrade_context(cmd, formula_installer, dependants: [upgraded_dependent, skipped_dependent])

      allow(Homebrew::Upgrade)
        .to receive_messages(upgrade_formulae: [formula_installer], upgrade_dependents: [upgraded_dependent])

      cmd.upgrade_outdated_formulae!([])
    end

    it "reports only successful version changes in the final summary" do
      expect(cmd.final_upgrade_summary).to have_attributes(
        version_changes:           contain_exactly(version_change("testball", "0.1", "0.2").with(from_source: true)),
        dependent_version_changes: contain_exactly(version_change("upgraded-dependent", "0.1", "0.2")),
      )
    end
  end

  context "with a dependant that does not pour its bottle" do
    before do
      formula_installer = FormulaInstaller.new(outdated_formula("testball"))
      dependants = %w[poured-dependant source-dependant].map { |name| outdated_formula(name) }
      allow(dependants.last).to receive(:pour_bottle?).and_return(false)

      stub_upgrade_context(cmd, formula_installer, dependants:)
      allow(Homebrew::Upgrade)
        .to receive_messages(upgrade_formulae: [formula_installer], upgrade_dependents: dependants)
    end

    context "with a dry run" do
      let(:cmd) { described_class.new(["--dry-run", "testball"]) }

      it "marks only that dependant as built from source in the plan" do
        expect { show_dry_run_plan(cmd) }.to output(<<~EOS).to_stdout
          ==> Would upgrade 1 requested outdated package
          testball          0.1 -> 0.2  (from source)
          ==> Would upgrade 2 dependents
          poured-dependant  0.1 -> 0.2
          source-dependant  0.1 -> 0.2  (from source)
        EOS
      end
    end

    context "with a real upgrade" do
      let(:cmd) { described_class.new(["testball"]) }

      it "marks only that dependant as built from source in the final summary" do
        cmd.upgrade_outdated_formulae!([])
        %w[testball poured-dependant source-dependant].each { |name| Homebrew.messages.package_installed(name, 0.0) }

        expect { cmd.show_final_upgrade_summary }.to output(<<~EOS).to_stdout
          ==> Upgraded 1 requested outdated package
          testball          0.1 -> 0.2  (from source)
          ==> Upgraded 2 dependents
          poured-dependant  0.1 -> 0.2
          source-dependant  0.1 -> 0.2  (from source)
        EOS
      end
    end
  end

  it_behaves_like "reinstall_pkgconf_if_needed"

  it "skips the upgrade prompt when the preview has no changes" do
    allow(cmd).to receive(:upgrade_outdated_formulae!)
    expect(cmd.preview_upgrades([], nil)).to be_empty
  end

  it "keeps failed lookups out of the list of packages to upgrade" do
    command = described_class.new(["--dry-run", "missing"])
    error = FormulaOrCaskUnavailableError.new("missing")
    stub_resolved_items(command, [error])
    expect(command.upgrade_targets(ask: false)).to eq([[], [], [error]])
  end
end
