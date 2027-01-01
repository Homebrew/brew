# typed: strict
# frozen_string_literal: true

require "cask/installer"
require "install"
require "dependency"
require "test/support/fixtures/testball"

RSpec.describe Homebrew::Install do
  sig { returns(Testball) }
  let(:installed_formula) { Testball.new }

  describe ".perform_preinstall_checks" do
    before do
      allow(described_class).to receive(:check_prefix)
      allow(described_class).to receive(:check_cpu)
      allow(described_class).to receive(:attempt_directory_creation)
    end

    specify "::perform_preinstall_checks runs non-fatal preinstall diagnostics", :aggregate_failures do
      expect(Homebrew::Diagnostic).to receive(:checks).with(:supported_configuration_checks, fatal: false).ordered
      expect(Homebrew::Diagnostic).to receive(:checks).with(:preinstall_checks, fatal: false).ordered
      expect(Homebrew::Diagnostic).to receive(:checks).with(:fatal_preinstall_checks).ordered

      described_class.perform_preinstall_checks
    end
  end

  describe "::perform_preinstall_checks before the diagnostics" do
    before { allow(Homebrew::Diagnostic).to receive(:checks) }

    it "refuses to install on a PowerPC Mac", :needs_macos do
      allow(Hardware::CPU).to receive(:ppc?).and_return(true)

      expect { described_class.perform_preinstall_checks }
        .to raise_error(SystemExit).and output(/Homebrew does not support PowerPC Macs\./).to_stderr
    end

    it "carries on when a required directory cannot be created" do
      blocking_file = mktmpdir/"file"
      FileUtils.touch blocking_file
      allow(Keg).to receive(:must_exist_directories).and_return([blocking_file/"directory"])
      expect(Homebrew::Diagnostic).to receive(:checks).with(:fatal_preinstall_checks)

      described_class.perform_preinstall_checks
    end
  end

  describe ".check_prefix" do
    before do
      stub_const("HOMEBREW_PREFIX", Pathname("/opt/homebrew"))
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", "/opt/homebrew")
      allow(Hardware::CPU).to receive_messages(intel?: true, in_rosetta2?: false)
    end

    specify "::check_prefix enforces macOS prefixes only on macOS", :aggregate_failures do
      if OS.mac?
        expect { described_class.check_prefix }.to raise_error(SystemExit)
      else
        expect { described_class.check_prefix }.not_to raise_error
      end
    end
  end

  describe ".check_formula_tap" do
    before do
      installed_formula.prefix.mkpath
      allow(installed_formula).to receive(:tap).and_return(Tap.fetch("other/tap"))
    end

    it "rejects a formula installed from a different tap" do
      tab = Tab.create(installed_formula)
      tab.tap = Tap.fetch("original/tap")
      tab.write

      expect { described_class.check_formula_tap(installed_formula) }.to raise_error(SystemExit)
    end

    it "allows an installation without a recorded tap" do
      tab = Tab.create(installed_formula)
      tab.tap = nil
      tab.write

      expect { described_class.check_formula_tap(installed_formula) }.not_to raise_error
    end
  end

  describe "::install_formula?" do
    it "keeps dependencies in the install plan if the formula is unlinked during the check" do
      installed_formula.bin.mkpath
      Keg.new(installed_formula.prefix).link
      allow(installed_formula).to receive(:linked?).and_return(true, false)

      expect(described_class.install_formula?(installed_formula, only_dependencies: true)).to be(true)
    end

    test_each_hash({
      provided_by_macos: "brew info testball",
      versioned_formula: "brew link testball",
    }) do |reason, command|
      it "suggests `#{command}` for an installed #{reason} keg-only formula" do
        installed_formula.bin.mkpath
        allow(installed_formula).to receive_messages(keg_only?: true, keg_only_reason: KegOnlyReason.new(reason, ""))

        expect { described_class.install_formula?(installed_formula) }.to output(/^  #{command}$/).to_stderr
      end
    end

    it "suggests reinstalling a linked keg-only formula" do
      installed_formula.bin.mkpath
      Keg.new(installed_formula.prefix).link
      allow(installed_formula).to receive_messages(keg_only?:       true,
                                                   keg_only_reason: KegOnlyReason.new(:provided_by_macos, ""))

      expect { described_class.install_formula?(installed_formula, force: true) }.to output(/reinstall/).to_stderr
    end

    sig { params(formula: Formula, version: String).returns(Keg) }
    def keg_with_receipt(formula, version)
      prefix = formula.rack/version
      prefix.mkpath
      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.write
      Keg.new(prefix)
    end

    it "refuses to install a HEAD-only formula without `--HEAD`" do
      allow(installed_formula).to receive(:stable).and_return(nil)

      expect { described_class.install_formula?(installed_formula) }
        .to raise_error(SystemExit).and output(<<~EOS).to_stderr
          Error: testball is a HEAD-only formula.
          To install it, run:
            brew install --HEAD testball
        EOS
    end

    it "suggests reinstalling an optlinked keg-only formula", :aggregate_failures do
      keg_with_receipt(installed_formula, "0.1").optlink
      allow(installed_formula).to receive(:keg_only?).and_return(true)

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(false)
      end.to output(<<~EOS).to_stderr
        Warning: testball 0.1 is already installed and up-to-date.
        To reinstall 0.1, run:
          brew reinstall testball
      EOS
    end

    it "explains how to upgrade a pinned keg-only formula", :aggregate_failures do
      keg_with_receipt(installed_formula, "0.0.1").optlink
      allow(installed_formula).to receive_messages(keg_only?: true, pinned?: true)

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(false)
      end.to output(<<~EOS).to_stderr
        Error: testball 0.0.1 is already installed.
        To upgrade to 0.1, run:
          brew unpin testball && brew upgrade testball
      EOS
    end

    it "upgrades a linked outdated formula", :aggregate_failures do
      ENV.delete("HOMEBREW_NO_INSTALL_UPGRADE")
      keg_with_receipt(installed_formula, "0.0.1").link

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(true)
      end.to output("testball 0.0.1 is already installed but outdated (so it will be upgraded).\n").to_stdout
    end

    it "explains how to upgrade a linked outdated formula when upgrades on install are disabled",
       :aggregate_failures do
      ENV["HOMEBREW_NO_INSTALL_UPGRADE"] = "1"
      keg_with_receipt(installed_formula, "0.0.1").link

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(false)
      end.to output(<<~EOS).to_stderr
        Error: testball 0.0.1 is already installed
        To upgrade to 0.1, run:
          brew upgrade testball
      EOS
    end

    it "asks to unlink the stable version before installing HEAD", :aggregate_failures, :no_api do
      head_formula = formula("testhead", spec: :head) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testhead-1.0.tar.gz"
        head "https://brew.sh/testhead.git"
      end
      keg_with_receipt(head_formula, "1.0").link

      expect do
        expect(described_class.install_formula?(head_formula, head: true)).to be(false)
      end.to output("Error: testhead 1.0 is already installed\nTo install HEAD, first run:\n  brew unlink testhead\n")
        .to_stderr
    end

    it "names the linked version when another version is already installed", :aggregate_failures do
      installed_formula.bin.mkpath
      keg_with_receipt(installed_formula, "0.0.1").link

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(false)
      end.to output("Warning: testball 0.1 is already installed.\nThe currently linked version is: 0.0.1\n")
        .to_stderr
    end

    it "reinstalls an unlinked installed version when overwriting" do
      installed_formula.bin.mkpath

      expect(described_class.install_formula?(installed_formula, overwrite: true)).to be(true)
    end

    it "explains how to migrate a formula installed under its old name", :aggregate_failures do
      allow(installed_formula).to receive_messages(migration_needed?: true, oldnames_to_migrate: ["oldball"])

      expect do
        expect(described_class.install_formula?(installed_formula)).to be(false)
      end.to output(<<~EOS).to_stderr
        Warning: oldball is already installed, it's just not migrated.
        To migrate this formula, run:
          brew migrate testball
        Or to force-install it, run:
          brew install testball --force
      EOS
    end

    context "when an older formula it replaces is installed" do
      sig { returns(Formula) }
      let(:old_formula) { formula("old-testball", url: "https://brew.sh/old-testball-1.0.tar.gz") }

      before do
        old_formula.prefix.mkpath
        allow(installed_formula).to receive(:old_installed_formulae).and_return([old_formula])
      end

      it "suggests linking the older formula if it is unlinked", :aggregate_failures do
        expect do
          expect(described_class.install_formula?(installed_formula)).to be(false)
        end.to output(<<~EOS).to_stderr
          Warning: old-testball 1.0 is already installed but is not linked.
          To link this version, run:
            brew link old-testball
        EOS
      end

      it "says that the linked older formula is already installed" do
        Keg.new(old_formula.prefix).link

        expect { described_class.install_formula?(installed_formula) }
          .to output("Warning: old-testball 1.0 is already installed.\n").to_stderr
      end
    end
  end

  test_each([false, true]) do |on_request|
    context "with on_request=#{on_request}" do
      before do
        installed_formula.prefix.mkpath
        tab = Tab.create(installed_formula)
        tab.installed_on_request = on_request
        tab.write
      end

      it "preserves on_request when preparing to reinstall a formula as a dependency" do
        expect(described_class.formula_installers([installed_formula], installed_on_request: false)
                              .map(&:installed_on_request?)).to eq([on_request])
      end
    end
  end

  describe "::fetch_formulae" do
    sig { returns(FormulaInstaller) }
    subject(:bad_fi) { FormulaInstaller.new(formula("bad-bottle", url: "foo-1.0")) }

    sig { returns(FormulaInstaller) }
    let!(:good_fi) { FormulaInstaller.new(formula("good-bottle", url: "foo-1.0")) }

    before do
      [good_fi, bad_fi].each do |fi|
        allow(fi).to receive(:prelude_fetch)
        allow(fi).to receive(:prelude)
      end
      allow(good_fi).to receive(:enqueue_fetch)
      allow(bad_fi).to receive(:enqueue_fetch).and_raise("unexpected failure")
    end

    it "skips formulae whose fetch steps raise and continues with the rest", :aggregate_failures do
      expect(Utils::Analytics).to receive(:report_installs).with(formulae: [good_fi])
      expect do
        expect(described_class.fetch_formulae([good_fi, bad_fi]))
          .to eq([good_fi])
      end.to output(/Error: bad-bottle: unexpected failure/).to_stderr
    end
  end

  describe "::reject_failed_downloads" do
    context "with a failed formula download" do
      sig { returns(Formula) }
      subject(:bad_formula) { formula("bad-bottle", url: "foo-1.0") }

      sig { returns(Homebrew::DownloadQueue) }
      let(:download_queue) do
        bottle_spec = BottleSpecification.new
        bottle_spec.sha256(arm64_big_sur: "deadbeef" * 8)
        failed_bottle = Bottle.new(bad_formula, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur))
        instance_double(Homebrew::DownloadQueue, failed_downloads: [failed_bottle])
      end

      it "keeps the remaining formulae and clears the failed fetch",
         :aggregate_failures do
        good_formula = formula("good-bottle", url: "foo-1.0")
        FormulaInstaller.fetched.merge([bad_formula, good_formula])
        installers = [bad_formula, good_formula].map { |f| instance_double(FormulaInstaller, formula: f) }
        expect(described_class.reject_failed_downloads(installers, download_queue:)).to eq([installers.last])
        expect(FormulaInstaller.fetched).to contain_exactly(good_formula)
      end
    end

    context "when an API source download fails" do
      sig { returns(Formula) }
      subject(:bad_formula) { formula("bad-source", url: "foo-1.0") }

      sig { returns(Homebrew::API::SourceDownload) }
      let(:failed_download) do
        Homebrew::API::SourceDownload.new(
          "https://brew.sh/bad-source.rb",
          Checksum.new("aa" * 32),
          formula: bad_formula,
        )
      end

      it "clears fetched state" do
        good_formula = formula("good-source", url: "foo-1.0")
        FormulaInstaller.fetched.merge([bad_formula, good_formula])

        expect([described_class.unmark_failed_formulae([failed_download]), FormulaInstaller.fetched])
          .to match([eq([bad_formula.full_name]), contain_exactly(good_formula)])
      end
    end

    describe ".unmark_failed_formulae" do
      sig { returns(Formula) }
      subject(:bad_formula) { formula("shared-name", url: "foo-1.0") }

      sig { returns(Formula) }
      let(:other_formula) { formula("shared-name", tap: Tap.fetch("other", "tap"), url: "foo-1.0") }

      it "does not clear a same-named formula from another tap" do
        failed_resource = bad_formula.resource
        raise "formula resource unavailable" if failed_resource.nil?

        FormulaInstaller.fetched.merge([bad_formula, other_formula])

        expect([described_class.unmark_failed_formulae([failed_resource]), FormulaInstaller.fetched])
          .to match([eq([bad_formula.full_name]), contain_exactly(other_formula)])
      end
    end
  end

  describe "::install_formula" do
    it "preserves the linked keg when another formula class already attempted the upgrade" do
      formula = Testball.new
      formula.bin.mkpath
      (formula.bin/"testball").write "installed"
      Tab.create(formula).write
      keg = Keg.new(formula.prefix)
      keg.link
      installer = FormulaInstaller.new(formula)
      FormulaInstaller.attempted << Class.new(Testball).new
      allow(installer).to receive(:install).and_raise("unexpected duplicate installation")

      expect { described_class.install_formula(installer, upgrade: true) }.not_to change(keg, :linked?)
    end

    it "reports the original failure when the previous keg cannot be linked again", :aggregate_failures do
      keg = instance_double(Keg, linked?: true, unlink: nil)
      installer = FormulaInstaller.new(installed_formula)
      allow(Homebrew::Upgrade).to receive(:outdated_kegs).and_return([keg])
      allow(installer).to receive(:install).and_raise("build failed")
      expect(keg).to receive(:link).and_raise("link failed")

      expect { described_class.install_formula(installer, upgrade: true) }.to raise_error("build failed")
    end
  end

  describe "::install_formulae" do
    sig { returns(Formula) }
    let(:bad_formula) { formula("bad-build", url: "foo-1.0") }

    context "with an installed keg-only formula" do
      sig { returns(Formula) }
      let(:test_formula) do
        formula("keg-only") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/keg-only-2.0.tar.gz"
          keg_only :versioned_formula
        end
      end

      before do
        (test_formula.rack/"1.0").mkpath
        tab = Tab.empty
        tab.tabfile = test_formula.rack/"1.0"/AbstractTab::FILENAME
        tab.write
        Keg.new(test_formula.rack/"1.0").optlink
      end

      it "only prints the upgrade group" do
        expect do
          described_class.install_formulae([FormulaInstaller.new(test_formula, ignore_deps: true)], dry_run: true)
        end.to output(<<~EOS).to_stdout
          ==> Would upgrade 1 formula:
          keg-only 1.0 -> 2.0
          ==> 1 formula that would build from source
          keg-only
        EOS
      end
    end

    context "for an installed formula" do
      sig { returns(Formula) }
      let(:test_formula) { formula("installed", url: "https://brew.sh/installed-2.0.tar.gz") }

      before do
        test_formula.prefix.mkpath
        tab = Tab.empty
        tab.tabfile = test_formula.prefix/AbstractTab::FILENAME
        tab.write
      end

      it "preserves the requested reinstall action" do
        expect do
          described_class.install_formulae([FormulaInstaller.new(test_formula, ignore_deps: true)],
                                           dry_run: true, dry_run_action: "reinstall")
        end.to output(<<~EOS).to_stdout
          ==> Would reinstall 1 formula:
          installed 2.0
          ==> 1 formula that would build from source
          installed
        EOS
      end
    end

    sig { params(installed: Formula, version: String).void }
    def write_receipt(installed, version)
      (installed.rack/version).mkpath
      tab = Tab.empty
      tab.tabfile = installed.rack/version/AbstractTab::FILENAME
      tab.write
    end

    sig { params(installed: Formula).void }
    def print_install_plan(installed)
      described_class.install_formulae([FormulaInstaller.new(installed, ignore_deps: true)], dry_run: true)
    end

    context "when installing only dependencies" do
      sig { returns(FormulaInstaller) }
      subject(:installer) { FormulaInstaller.new(requested, only_deps: true) }

      sig { returns(Formula) }
      let(:requested) { formula("requested", url: "https://brew.sh/requested-2.0.tar.gz") }

      before do
        dependency = formula("dependency", url: "https://brew.sh/dependency-1.0.tar.gz")
        allow(installer).to receive(:compute_dependencies)
          .and_return([instance_double(Dependency, to_formula: dependency)])
      end

      test_each([nil, "1.0", "2.0"]) do |installed_version|
        it "only lists dependencies for installed version #{installed_version.inspect}" do
          write_receipt(requested, installed_version) if installed_version
          expect do
            described_class.install_formulae([installer], dry_run: true)
          end.to output(<<~EOS).to_stdout
            ==> Would install 1 dependency for requested:
            dependency 1.0
            ==> 1 formula that would build from source
            dependency
          EOS
        end
      end
    end

    context "with a dry-run plan" do
      sig { returns(Formula) }
      subject(:test_formula) { formula("testball", url: "https://brew.sh/testball-0.2.tar.gz") }

      sig { returns(FormulaInstaller) }
      let(:installer) { FormulaInstaller.new(test_formula) }

      before do
        bottled_dependency = formula("bottled-dependency", url: "https://brew.sh/bottled-dependency-1.0.tar.gz")
        allow(test_formula).to receive(:bottle).and_return(instance_double(Bottle, fetch_tab: nil, bottle_size: 500))
        allow(bottled_dependency).to receive(:bottle).and_return(instance_double(Bottle, compatible_locations?: true))
        source_dependency = formula("source-dependency", url: "https://brew.sh/source-dependency-1.0.tar.gz")

        allow(installer).to receive_messages(
          pour_bottle?:         true,
          compute_dependencies: [bottled_dependency, source_dependency].map do |dependency|
            instance_double(Dependency, to_formula: dependency)
          end,
        )
      end

      it "lists bottle sizes and source builds" do
        expect do
          described_class.install_formulae([installer], dry_run: true)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          testball            0.2  (500B)
          ==> Would install 2 dependencies for testball:
          bottled-dependency  1.0
          source-dependency   1.0
          ==> 1 formula that would build from source
          source-dependency
        EOS
      end
    end

    context "when installing the same version" do
      sig { returns(Formula) }
      let(:test_formula) { formula("current", url: "https://brew.sh/current-2.0.tar.gz") }

      before do
        test_formula.prefix.mkpath
        tab = Tab.empty
        tab.tabfile = test_formula.prefix/AbstractTab::FILENAME
        tab.write
      end

      it "does not describe the installation as an upgrade" do
        expect do
          described_class.install_formulae([FormulaInstaller.new(test_formula, ignore_deps: true)], dry_run: true)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          current 2.0
          ==> 1 formula that would build from source
          current
        EOS
      end
    end

    context "with multiple installed versions" do
      sig { returns(Formula) }
      let(:test_formula) { formula("multiple", url: "https://brew.sh/multiple-2.0.tar.gz") }

      before { %w[1.9 1.10].each { |version| write_receipt(test_formula, version) } }

      test_each([false, true]) do |optlinked|
        it "chooses the installed version for the upgrade summary with optlinked=#{optlinked}" do
          Keg.new(test_formula.rack/"1.9").optlink if optlinked
          expected_version = optlinked ? "1.9" : "1.10"
          expect { print_install_plan(test_formula) }.to output(<<~EOS).to_stdout
            ==> Would upgrade 1 formula:
            multiple #{expected_version} -> 2.0
            ==> 1 formula that would build from source
            multiple
          EOS
        end
      end
    end

    context "when the opt link is dangling" do
      sig { returns(Formula) }
      let(:test_formula) { formula("stale", url: "https://brew.sh/stale-2.0.tar.gz") }

      before do
        test_formula.opt_prefix.dirname.mkpath
        FileUtils.ln_s(test_formula.rack/"1.0", test_formula.opt_prefix)
      end

      it "prints an install plan" do
        expect do
          described_class.install_formulae([FormulaInstaller.new(test_formula, ignore_deps: true)], dry_run: true)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          stale 2.0
          ==> 1 formula that would build from source
          stale
        EOS
      end
    end

    context "with a receiptless keg" do
      sig { returns(Formula) }
      let(:test_formula) { formula("incomplete", url: "https://brew.sh/incomplete-2.0.tar.gz") }

      before do
        (test_formula.rack/"1.0").mkpath
      end

      test_each([false, true]) do |optlinked|
        it "prints an install plan with optlinked=#{optlinked}" do
          if optlinked
            test_formula.opt_prefix.dirname.mkpath
            FileUtils.ln_s(test_formula.rack/"1.0", test_formula.opt_prefix)
          end
          expect { print_install_plan(test_formula) }.to output(<<~EOS).to_stdout
            ==> Would install 1 formula:
            incomplete 2.0
            ==> 1 formula that would build from source
            incomplete
          EOS
        end
      end
    end

    context "with a higher receiptless keg" do
      sig { returns(Formula) }
      let(:test_formula) { formula("mixed", url: "https://brew.sh/mixed-2.0.tar.gz") }

      before do
        write_receipt(test_formula, "1.0")
        (test_formula.rack/"1.9").mkpath
      end

      test_each([false, true]) do |optlinked|
        it "uses the complete keg with optlinked=#{optlinked}" do
          if optlinked
            test_formula.opt_prefix.dirname.mkpath
            FileUtils.ln_s(test_formula.rack/"1.9", test_formula.opt_prefix)
          end
          expect { print_install_plan(test_formula) }.to output(<<~EOS).to_stdout
            ==> Would upgrade 1 formula:
            mixed 1.0 -> 2.0
            ==> 1 formula that would build from source
            mixed
          EOS
        end
      end
    end

    context "with a formula from another tap" do
      sig { returns(Tap) }
      let(:other_tap) { Tap.fetch("other", "tap") }

      it "lists the source build of a formula its tap has a bottle for" do
        bottled = formula("tapped", tap: other_tap, url: "https://brew.sh/tapped-2.0") do
          T.bind(self, T.class_of(Formula))

          bottle do
            sha256 cellar: :any_skip_relocation, all: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
          end
        end
        source_installer = FormulaInstaller.new(bottled, ignore_deps:                true,
                                                         build_from_source_formulae: [bottled.full_name])

        expect { described_class.install_formulae([source_installer], dry_run: true) }.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          other/tap/tapped 2.0
          ==> 1 formula that would build from source
          other/tap/tapped
        EOS
      end

      it "leaves out a formula its tap has no bottle for" do
        unbottled = formula("prebuilt", tap: other_tap, url: "https://brew.sh/prebuilt-2.0")

        expect { print_install_plan(unbottled) }.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          other/tap/prebuilt 2.0
        EOS
      end
    end

    it "returns installed formulae without cleaning them inline when cleanup is deferred", :aggregate_failures do
      formula = formula("good-bottle", url: "foo-1.0")
      formula_installer = instance_double(FormulaInstaller, formula:)

      expect(described_class).to receive(:install_formula).with(formula_installer, upgrade: false)
      expect(Homebrew::Cleanup).not_to receive(:install_formula_clean!)

      expect(described_class.install_formulae([formula_installer], cleanup: false)).to eq([formula])
    end

    it "skips a formula whose install raises and continues with the rest", :aggregate_failures do
      bad_fi = instance_double(FormulaInstaller, formula: formula("bad-bottle", url: "foo-1.0"))
      good_fi = instance_double(FormulaInstaller, formula: formula("good-bottle", url: "foo-1.0"))
      allow(Homebrew::Cleanup).to receive(:install_formula_clean!)
      allow(described_class).to receive(:install_formula).with(bad_fi, upgrade: false)
                                                         .and_raise("gzip decompression failed")
      expect(described_class).to receive(:install_formula).with(good_fi, upgrade: false)

      expect { described_class.install_formulae([bad_fi, good_fi]) }
        .to output(/Error: bad-bottle: gzip decompression failed/).to_stderr
    end

    it "skips a formula whose build fails and continues with the rest", :aggregate_failures do
      bad_formula = formula("bad-build", url: "foo-1.0")
      bad_fi = instance_double(FormulaInstaller, formula: bad_formula)
      good_fi = instance_double(FormulaInstaller, formula: formula("good-build", url: "foo-1.0"))
      error = BuildError.new(bad_formula, "make", ["install"], {})

      allow(Homebrew::Cleanup).to receive(:install_formula_clean!)
      allow(described_class).to receive(:install_formula).with(bad_fi, upgrade: false).and_raise(error)
      expect(described_class).to receive(:install_formula).with(good_fi, upgrade: false)
      expect(Utils::Analytics).to receive(:report_build_error).with(error)
      expect(error).to receive(:dump).with(verbose: false)

      expect(described_class.install_formulae([bad_fi, good_fi])).to eq([good_fi.formula])
    end

    it "separates a failed build from the output that follows" do
      bad_formula = formula("bad-build", url: "foo-1.0")
      bad_fi = instance_double(FormulaInstaller, formula: bad_formula)
      error = BuildError.new(bad_formula, "make", ["install"], {})

      allow(described_class).to receive(:install_formula).with(bad_fi, upgrade: false).and_raise(error)
      allow(Utils::Analytics).to receive(:report_build_error).with(error)
      allow(error).to receive(:dump).with(verbose: false)

      expect { described_class.install_formulae([bad_fi]) }.to output("\n").to_stdout
    end
  end

  describe "::finish_installation" do
    it "cleans packages before reporting caveats", :aggregate_failures do
      formula = instance_double(Formula)
      cask = instance_double(Cask::Cask)

      expect(Homebrew::Cleanup).to receive(:install_clean!)
        .with(formulae: [formula], casks: [cask])
        .ordered
      expect(Homebrew::Cleanup).to receive(:periodic_clean!).with(dry_run: false).ordered
      expect(Homebrew.messages).to receive(:display_messages)
        .with(force_caveats: true, display_times: true)
        .ordered

      described_class.finish_installation(formulae: [formula], casks: [cask], display_times: true)
    end
  end

  describe "::enqueue_cask_installers" do
    it "returns the installers whose downloads were enqueued", :aggregate_failures do
      installer = instance_double(Cask::Installer)

      expect(installer).to receive(:enqueue_downloads)

      expect(described_class.enqueue_cask_installers([installer])).to eq([installer])
    end

    it "skips casks whose enqueue raises and continues with the rest", :aggregate_failures do
      bad_installer = instance_double(Cask::Installer, cask: instance_double(Cask::Cask, to_s: "bad-cask"))
      allow(bad_installer).to receive(:download_failed!)
      allow(bad_installer).to receive(:enqueue_downloads)
        .and_raise(URI::InvalidURIError, 'bad URI (is not URI?): "https://example.com/bad -cask.dmg"')
      good_installer = instance_double(Cask::Installer, enqueue_downloads: nil)

      expect do
        expect(described_class.enqueue_cask_installers([bad_installer, good_installer])).to eq([good_installer])
      end.to output(/Error: bad-cask: bad URI/).to_stderr
    end

    it "marks casks whose enqueue raises as failed so a dependant cask stops before installing them",
       :aggregate_failures do
      installer = instance_double(Cask::Installer, cask: instance_double(Cask::Cask, to_s: "disabled-cask"))
      allow(installer).to receive(:enqueue_downloads).and_raise(Cask::CaskError, "disabled-cask has been disabled")

      expect(installer).to receive(:download_failed!)

      expect { described_class.enqueue_cask_installers([installer]) }.to output(/disabled-cask/).to_stderr
    end
  end

  describe "::fetch_cask_dependencies" do
    it "enqueues dependency downloads once the cask downloads have been fetched", :aggregate_failures do
      installer = instance_double(Cask::Installer)
      download_queue = instance_double(Homebrew::DownloadQueue, failed_downloads: [])

      expect(installer).to receive(:enqueue_dependency_downloads).ordered
      expect(download_queue).to receive(:fetch).with(heading: "Fetching dependency downloads").ordered

      described_class.fetch_cask_dependencies([installer], download_queue:)
    end

    it "marks casks whose downloads failed before resolving dependencies", :aggregate_failures do
      downloader = instance_double(Cask::Download)
      installer = instance_double(Cask::Installer, downloader:, enqueue_dependency_downloads: nil)
      download_queue = instance_double(Homebrew::DownloadQueue, failed_downloads: [downloader], fetch: nil)

      allow(installer).to receive(:download_failed?).and_return(false, true)
      expect(installer).to receive(:download_failed!).ordered
      expect(installer).to receive(:enqueue_dependency_downloads).ordered

      described_class.fetch_cask_dependencies([installer], download_queue:)
    end

    it "skips casks whose dependency resolution raises and continues with the rest", :aggregate_failures do
      bad_installer = instance_double(Cask::Installer, cask: instance_double(Cask::Cask, to_s: "bad-cask"))
      allow(bad_installer).to receive(:enqueue_dependency_downloads).and_raise("unexpected nil primary_container")
      good_installer = instance_double(Cask::Installer)
      download_queue = instance_double(Homebrew::DownloadQueue, failed_downloads: [], fetch: nil)

      expect(good_installer).to receive(:enqueue_dependency_downloads)

      expect { described_class.fetch_cask_dependencies([bad_installer, good_installer], download_queue:) }
        .to output(/Error: bad-cask: unexpected nil primary_container/).to_stderr
    end
  end

  describe "::mark_failed_cask_downloads" do
    it "marks cask installers whose downloads failed" do
      downloader = instance_double(Cask::Download)
      installer = instance_double(Cask::Installer, downloader:, download_failed?: false)
      download_queue = instance_double(Homebrew::DownloadQueue, failed_downloads: [downloader])

      expect(installer).to receive(:download_failed!)

      described_class.mark_failed_cask_downloads([installer], download_queue:)
    end

    it "marks dependency cask installers whose downloads failed", :aggregate_failures do
      dependency_downloader = instance_double(Cask::Download)
      dependency_installer = instance_double(Cask::Installer, downloader:       dependency_downloader,
                                                              download_failed?: false)
      installer = instance_double(Cask::Installer, downloader:                 instance_double(Cask::Download),
                                                   download_failed?:           false,
                                                   dependency_cask_installers: [dependency_installer])
      download_queue = instance_double(Homebrew::DownloadQueue, failed_downloads: [dependency_downloader])

      expect(installer).not_to receive(:download_failed!)
      expect(dependency_installer).to receive(:download_failed!)

      described_class.mark_failed_cask_downloads([installer], download_queue:)
    end
  end

  describe "::bottle_download_size" do
    it "skips the size when the bottle manifest cannot be downloaded" do
      formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      bottle = instance_double(Bottle)
      download_error = DownloadError.new(instance_double(Resource::BottleManifest, download_queue_name: "testball"),
                                         RuntimeError.new("offline"))
      allow(bottle).to receive(:fetch_tab).and_raise(download_error)
      allow(formula).to receive(:bottle).and_return(bottle)

      expect(described_class.bottle_download_size(formula)).to be_nil
    end

    it "skips the size of a local bottle" do
      formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
      allow(formula).to receive_messages(
        local_bottle_path: Pathname("testball--0.1.big_sur.bottle.tar.gz"),
        bottle:            instance_double(Bottle, fetch_tab: nil, bottle_size: 500),
      )

      expect(described_class.bottle_download_size(formula)).to be_nil
    end
  end

  describe "::print_dry_run_dependencies" do
    sig { returns(Formula) }
    subject(:fresh) { formula("fresh-dep", url: "foo-1.0") }

    sig { returns(Formula) }
    let(:installed) { formula("installed-dep", url: "foo-1.0") }

    before do
      allow(fresh).to receive(:any_version_installed?).and_return(false)
      allow(installed).to receive(:any_version_installed?).and_return(true)
    end

    it "splits fresh installs and upgrades under separate headers" do
      deps = [
        instance_double(Dependency, to_formula: fresh),
        instance_double(Dependency, to_formula: installed),
      ]

      expect do
        described_class.print_dry_run_dependencies(Testball.new, deps) { |dep| version_change(dep.name, "1.0") }
      end
        .to output(/Would install 1 dependency.*fresh-dep.*Would upgrade 1 dependency.*installed-dep/m).to_stdout
    end
  end
end
