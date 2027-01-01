# typed: strict
# frozen_string_literal: true

require "upgrade"
require "install"
require "formula_installer"
require "dependency"
require "keg"
require "pkg_version"
require "test/support/fixtures/testball"

RSpec.describe Homebrew::Upgrade do
  sig { returns(Formula) }
  let(:dependant) { formula("dependant", url: "https://brew.sh/dependant-2.0") }

  describe "::upgrade_formula" do
    context "for an unlinked dependency installed at an older version" do
      sig { returns(Formula) }
      let(:python) { formula("python@3.14", url: "https://brew.sh/python-3.14.6.tgz") }

      before do
        ["2.7.14_2", "3.6.1", "3.6.4_4", "3.7.1"].each do |version|
          (python.rack/version).mkpath
          tab = Tab.empty
          tab.tabfile = python.rack/version/AbstractTab::FILENAME
          tab.write
        end
      end

      it "shows the version transition" do
        dependency = instance_double(Dependency, to_formula: python)
        formula_installer = instance_double(FormulaInstaller, formula:              Testball.new,
                                                              compute_dependencies: [dependency])

        expect { described_class.upgrade_formula(formula_installer, dry_run: true) }
          .to output(/Would upgrade.*python@3.14 3.7.1 -> 3.14.6/m).to_stdout
      end
    end

    it "reports a failed upgrade instead of aborting the rest of the batch", :aggregate_failures do
      formula_installer = instance_double(FormulaInstaller, formula: Testball.new)
      allow(Homebrew::Install).to receive(:install_formula).and_raise("gzip decompression failed")

      expect do
        expect(described_class.upgrade_formula(formula_installer)).to be(false)
      end.to output(/Error: testball: gzip decompression failed/).to_stderr
    end

    it "dumps a build failure instead of aborting the rest of the batch", :aggregate_failures do
      formula_installer = instance_double(FormulaInstaller, formula: Testball.new)
      error = BuildError.new(Testball.new, "make", [], {})
      allow(Homebrew::Install).to receive(:install_formula).and_raise(error)
      expect(error).to receive(:dump).with(verbose: true)

      expect(described_class.upgrade_formula(formula_installer, verbose: true)).to be(false)
      expect(Homebrew.failed?).to be(true)
    end
  end

  describe "::outdated_kegs" do
    it "finds the linked keg of a formula" do
      (dependant.prefix/"bin").mkpath
      FileUtils.touch dependant.prefix/"bin/dependant"
      keg = Keg.new(dependant.prefix)
      keg.link

      expect(described_class.outdated_kegs(dependant)).to eq([keg])
    end
  end

  describe "::print_upgrade_message" do
    it "shows the version an installed formula is upgraded from" do
      installed_prefix = dependant.rack/"1.0"
      installed_prefix.mkpath
      Keg.new(installed_prefix).optlink

      expect { described_class.print_upgrade_message(dependant, Options.create(["--with-foo"])) }
        .to output("==> Upgrading dependant\n  1.0 -> 2.0 --with-foo\n").to_stdout
    end
  end

  describe "::upgrade_formulae" do
    before { allow(Homebrew::Install).to receive(:source_build_formulae).and_return([]) }

    it "can defer cleanup until the batch has finished installing", :aggregate_failures do
      formula_installer = instance_double(FormulaInstaller, formula: Testball.new)

      allow(described_class).to receive(:upgrade_formula).with(
        formula_installer,
        dry_run:            false,
        verbose:            false,
        skip_formula_names: [],
        dependency_summary: nil,
      ).and_return(true)
      expect(Homebrew::Cleanup).not_to receive(:install_formula_clean!)

      expect(described_class.upgrade_formulae([formula_installer], fetch: false, cleanup: false))
        .to eq([formula_installer])
    end

    it "does not report formulae its caller prefetched" do
      formula_installer = instance_double(FormulaInstaller, formula: Testball.new)
      allow(described_class).to receive(:upgrade_formula).and_return(true)

      expect(Utils::Analytics).not_to receive(:report_installs)

      described_class.upgrade_formulae([formula_installer], fetch: false, cleanup: false)
    end

    context "with multiple formula upgrades" do
      sig { returns(T::Array[FormulaInstaller]) }
      let(:formula_installers) do
        fresh = formula("fresh-dependency", url: "https://brew.sh/fresh-dependency-2.0")
        installed = formula("installed-dependency", url: "https://brew.sh/installed-dependency-2.0")
        allow(fresh).to receive_messages(any_version_installed?: false, optlinked?: false, installed_kegs: [])
        (installed.rack/"1.0").mkpath
        tab = Tab.empty
        tab.tabfile = installed.rack/"1.0"/AbstractTab::FILENAME
        tab.write
        Keg.new(installed.rack/"1.0").optlink
        fresh_dependency = instance_double(Dependency, to_formula: fresh)
        installed_dependency = instance_double(Dependency, to_formula: installed)
        [
          instance_double(FormulaInstaller, formula:              Testball.new,
                                            compute_dependencies: [fresh_dependency, installed_dependency]),
          instance_double(FormulaInstaller, formula: Testball.new, compute_dependencies: [installed_dependency]),
        ]
      end

      before do
        allow(Homebrew::Install).to receive(:install_formula)
        allow(Homebrew::Install).to receive(:source_build_formulae).with(formula_installers)
                                                                   .and_return(["fresh-dependency"])
      end

      it "groups dependencies across upgrades" do
        allow(Homebrew::Cleanup).to receive(:install_cleanup_formulae).and_return([])
        dependency_summary = { install: [], upgrade: [] }
        described_class.upgrade_formulae(formula_installers, dry_run: true, dependency_summary:)

        expect do
          Homebrew::Install.print_dry_run_dependency_summary(dependency_summary)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 dependency:
          fresh-dependency      2.0         (from source)
          ==> Would upgrade 1 dependency:
          installed-dependency  1.0 -> 2.0
        EOS
      end

      it "records the dependencies as they were before the first upgrade" do
        allow(Homebrew::Install).to receive(:install_formula)
          .with(formula_installers.first, upgrade: true) do |formula_installer, **|
          FormulaInstaller.installed.merge(formula_installer.compute_dependencies.map(&:to_formula))
          dependency_rack = HOMEBREW_CELLAR/"installed-dependency"
          FileUtils.mv(dependency_rack/"1.0", dependency_rack/"2.0")
          Keg.new(dependency_rack/"2.0").optlink
        end
        dependency_summary = { install: [], upgrade: [] }
        described_class.upgrade_formulae(formula_installers, fetch: false, cleanup: false, dependency_summary:)

        expect(dependency_summary.transform_values(&:uniq)).to eq(
          install: [VersionChange.new(name: "fresh-dependency", new_version: "2.0", from_source: true)],
          upgrade: [VersionChange.new(name: "installed-dependency", old_version: "1.0", new_version: "2.0")],
        )
      end

      it "records only the dependency that a failed upgrade installed", :aggregate_failures do
        allow(Homebrew::Install).to receive(:install_formula)
          .with(formula_installers.first, upgrade: true) do |formula_installer, **|
          FormulaInstaller.installed << formula_installer.compute_dependencies.first.to_formula
          raise "build failed"
        end
        dependency_summary = { install: [], upgrade: [] }

        expect do
          described_class.upgrade_formulae(formula_installers, fetch: false, cleanup: false, dependency_summary:)
        end.to output("Error: testball: build failed\n").to_stderr
        expect(dependency_summary).to eq(
          install: [VersionChange.new(name: "fresh-dependency", new_version: "2.0", from_source: true)],
          upgrade: [],
        )
      end
    end

    context "with a dependency whose opt link is left over from an alias" do
      sig { returns(FormulaInstaller) }
      let(:formula_installer) do
        former_alias = formula("tool@1", url: "https://brew.sh/tool-1.1")
        aliased_keg = formula("tool", url: "https://brew.sh/tool-2.0").rack/"1.0"
        aliased_keg.mkpath
        tab = Tab.empty
        tab.tabfile = aliased_keg/AbstractTab::FILENAME
        tab.write
        former_alias.opt_prefix.make_relative_symlink(aliased_keg)
        former_alias_dependency = instance_double(Dependency, to_formula: former_alias)
        instance_double(FormulaInstaller, formula: Testball.new, compute_dependencies: [former_alias_dependency])
      end

      it "installs it without a version transition" do
        allow(Homebrew::Cleanup).to receive(:install_cleanup_formulae).and_return([])
        dependency_summary = { install: [], upgrade: [] }
        described_class.upgrade_formulae([formula_installer], dry_run: true, dependency_summary:)

        expect do
          Homebrew::Install.print_dry_run_dependency_summary(dependency_summary)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 dependency:
          tool@1 1.1
        EOS
      end
    end
  end

  describe "::formula_installers" do
    before do
      download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil)

      allow(Migrator).to receive(:migrate_if_needed)
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    end

    context "with an unlinked keg" do
      sig { returns(Testball) }
      let(:test_formula) { Testball.new }

      before do
        test_formula.prefix.mkpath
        Keg.new(test_formula.prefix).optlink
        allow(FormulaInstaller).to receive(:new).and_wrap_original do |original, *args, **kwargs|
          original.call(*args, **kwargs).tap do |installer|
            allow(installer).to receive_messages(fetch_bottle_tab: nil, determine_bottle_tab_attributes: nil)
          end
        end
      end

      it "keeps the keg unlinked" do
        installers = described_class.formula_installers([test_formula], flags: [])

        expect(installers.map(&:link_keg)).to eq([false])
      end

      test_each([true, false]) do |on_request|
        it "preserves on_request=#{on_request} from the keg's receipt" do
          tab = Tab.create(test_formula)
          tab.installed_on_request = on_request
          tab.write

          installers = described_class.formula_installers([test_formula], flags: [])
          expect(installers.map(&:installed_on_request?)).to eq([on_request])
        end
      end
    end

    context "when installed dependencies satisfy the bottle metadata" do
      sig { returns(Formula) }
      let(:dependent) { formula("dependent", url: "https://brew.sh/dependent-2.0") }

      before do
        formula_installer = instance_double(
          FormulaInstaller,
          bottle_tab_runtime_dependencies: { "dependency" => { "version" => "2.0", "revision" => "0" } },
          determine_bottle_tab_attributes: nil,
          fetch_bottle_tab:                nil,
          formula:                         dependent,
        )
        dependency = instance_double(Dependency)
        allow(described_class).to receive(:create_formula_installer).and_return(formula_installer)
        allow(Dependency).to receive(:new).with("dependency").and_return(dependency)
        allow(dependency).to receive(:installed?).with(minimum_version: Version.new("2.0"), minimum_revision: 0)
                                                 .and_return(true)
      end

      it "explains the match" do
        expect { described_class.formula_installers([dependent], flags: [], dependents: true) }.to output(
          "==> Not upgrading dependent: installed runtime dependencies satisfy bottle metadata\n",
        ).to_stdout
      end
    end

    context "with keg-only and non-keg-only formulae" do
      sig { returns(T::Array[FormulaInstaller]) }
      let(:installers) do
        names = %w[a b c d e f g h i j]
        formulae = names.map do |name|
          formula(name) do
            T.bind(self, T.class_of(Formula))
            url "https://brew.sh/#{name}-1.0"
            keg_only "to test keg only formulae ordered first without further order mutation" if %w[c
                                                                                                    h].include?(name)
          end
        end
        allow(described_class).to receive(:create_formula_installer) do |formula|
          instance_double(FormulaInstaller, determine_bottle_tab_attributes: nil, fetch_bottle_tab: nil, formula:)
        end

        described_class.formula_installers(formulae, flags: [])
      end

      it "keeps the requested order within each group" do
        expect(installers.map { |installer| installer.formula.name }).to eq(%w[c h a b d e f g i j])
      end
    end

    context "with formulae that depend on each other" do
      sig { returns(T::Array[Formula]) }
      let(:cyclic_formulae) do
        { "cyclic-a" => "cyclic-b", "cyclic-b" => "cyclic-a" }.map do |name, dependency|
          cyclic_formula = formula(name) do
            T.bind(self, T.class_of(Formula))
            url "https://brew.sh/#{name}-1.0"
            depends_on dependency
          end
          stub_formula_loader(cyclic_formula)
          cyclic_formula
        end
      end

      it "refuses to order them in developer mode" do
        ENV["HOMEBREW_DEVELOPER"] = "1"

        expect { described_class.formula_installers(cyclic_formulae, flags: []) }
          .to raise_error(CyclicDependencyError, /cyclic-a and cyclic-b/)
      end

      it "ignores the cycle otherwise" do
        ENV.delete("HOMEBREW_DEVELOPER")
        installers = described_class.formula_installers(cyclic_formulae, flags: [])

        expect(installers.map { |installer| installer.formula.name }).to contain_exactly("cyclic-a", "cyclic-b")
      end
    end

    context "when a formula cannot be upgraded" do
      it "reports why it cannot be installed and leaves it out", :aggregate_failures do
        allow_any_instance_of(FormulaInstaller).to receive(:fetch_bottle_tab)
          .and_raise(CannotInstallFormulaError, "dependant has been disabled")

        expect do
          expect(described_class.formula_installers([dependant], flags: [])).to be_empty
        end.to output("Error: dependant has been disabled\n").to_stderr
      end

      it "reports its unsatisfied requirements and leaves it out", :aggregate_failures do
        allow_any_instance_of(FormulaInstaller).to receive(:fetch_bottle_tab)
          .and_raise(UnsatisfiedRequirements.new([]))

        expect do
          expect(described_class.formula_installers([dependant], flags: [])).to be_empty
        end.to output("Error: dependant: Unsatisfied requirements failed this build.\n").to_stderr
      end
    end
  end

  describe "::dependants" do
    sig { returns(Formula) }
    let(:upgraded) { formula("upgraded", url: "https://brew.sh/upgraded-2.0") }

    it "does not look for dependants when the check is disabled", :aggregate_failures do
      ENV["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"] = "1"
      ENV.delete("HOMEBREW_NO_ENV_HINTS")
      expect(upgraded).not_to receive(:runtime_installed_formula_dependents)

      expect do
        expect(described_class.dependants([upgraded], flags: []).upgradeable).to be_empty
      end.to output(/`\$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` is set: not checking for outdated/).to_stderr
    end

    context "with outdated dependants" do
      sig { returns(T::Hash[String, Formula]) }
      let(:outdated_dependants) do
        %w[alpha zeta unbottled pinned-b pinned-a].to_h do |name|
          outdated_dependant = formula(name, url: "https://brew.sh/#{name}-2.0")
          allow(outdated_dependant).to receive_messages(outdated?: true, bottled?: name != "unbottled",
                                                        pinned?:   name.start_with?("pinned"))
          [name, outdated_dependant]
        end
      end

      before do
        allow(upgraded).to receive(:runtime_installed_formula_dependents).and_return(outdated_dependants.values)
        alpha_keg = instance_double(Keg, runtime_dependencies: [{ "full_name" => "zeta" }])
        allow(outdated_dependants.fetch("alpha")).to receive(:any_installed_keg).and_return(alpha_keg)
      end

      it "orders dependants after the dependants they were built against", :aggregate_failures do
        dependants = described_class.dependants([upgraded], flags: [])

        expect(dependants.upgradeable.map(&:name)).to eq(%w[zeta alpha])
        expect(dependants.pinned.map(&:name)).to eq(%w[pinned-a pinned-b])
      end

      it "skips dependants without a bottle" do
        expect(described_class.dependants([upgraded], flags: []).skipped.map(&:name)).to eq(%w[unbottled])
      end
    end
  end

  describe "::dependent_formula_installers" do
    sig { returns(FormulaInstaller) }
    subject(:installer) { FormulaInstaller.new(dependant) }

    sig { returns(Formula) }
    let(:primary) { Testball.new }

    it "excludes primary formulae without a caveat mode option", :aggregate_failures do
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [primary, dependant], pinned: [], skipped: [])
      options = a_hash_including(flags: [], dependents: true).and(satisfy { |opts| !opts.key?(:defer_caveats) })
      expect(described_class).to receive(:formula_installers).with([dependant], options).and_return([installer])
      expect(described_class.dependent_formula_installers(dependants, [primary], flags: []))
        .to eq([installer])
    end
  end

  describe "::upgrade_dependents" do
    sig { returns(Formula) }
    let!(:installed_dependent) { formula("installed-dependent", url: "https://brew.sh/installed-dependent-2.0") }

    it "returns installed dependents unless they are primary formulae" do
      primary_formula = formula("primary", url: "https://brew.sh/primary-2.0")
      FormulaInstaller.installed.merge([installed_dependent, primary_formula])
      dependants = Homebrew::Upgrade::Dependents.new(
        upgradeable: [installed_dependent, primary_formula], pinned: [], skipped: [],
      )

      expect(described_class.upgrade_dependents(dependants, [primary_formula], flags: []))
        .to contain_exactly(installed_dependent)
    end

    context "with pinned and unbottled dependants" do
      sig { returns(Homebrew::Upgrade::Dependents) }
      let(:dependants) do
        Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [installed_dependent], skipped: [dependant])
      end

      it "explains why they are not upgraded" do
        warnings = <<~EOS
          Warning: Not upgrading 1 pinned dependent:
          Warning: The following dependents of upgraded formulae are outdated but will not
          be upgraded because they are not bottled:
            dependant
        EOS

        expect { described_class.upgrade_dependents(dependants, [], flags: []) }
          .to output(warnings).to_stderr.and output("installed-dependent 2.0\n").to_stdout
      end
    end

    context "with a dependant whose upgrade installs dependencies" do
      sig { returns(Homebrew::Install::DependencySummary) }
      let(:dependency_summary) { { install: [], upgrade: [] } }

      sig { returns(Formula) }
      let(:dependant_dependency) { formula("dependant-dependency", url: "https://brew.sh/dependant-dependency-2.0") }

      before do
        allow(Homebrew::Install).to receive(:install_formula) { FormulaInstaller.installed << dependant_dependency }
        allow(Homebrew::Install).to receive(:source_build_formulae).and_return(["dependant-dependency"])
      end

      sig { returns(T::Array[Formula]) }
      def upgrade_dependant
        installer = instance_double(
          FormulaInstaller,
          formula:                         dependant,
          bottle_tab_runtime_dependencies: {},
          compute_dependencies:            [instance_double(Dependency, to_formula: dependant_dependency)],
        )
        dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant], pinned: [], skipped: [])
        described_class.upgrade_dependents(dependants, [], flags: [], cleanup: false,
                                           prefetched_formula_installers: [installer], dependency_summary:)
      end

      it "records them" do
        upgrade_dependant

        expect(dependency_summary).to eq(
          install: [VersionChange.new(name: "dependant-dependency", new_version: "2.0", from_source: true)],
          upgrade: [],
        )
      end

      it "leaves out those that an earlier upgrade installed" do
        FormulaInstaller.installed << dependant_dependency
        upgrade_dependant

        expect(dependency_summary).to eq(install: [], upgrade: [])
      end
    end
  end

  describe "::upgrade_dependents after upgrading a formula outside homebrew/core" do
    sig { returns(Formula) }
    let(:broken) { installed_dependant("broken-dependant") }

    sig { returns(T::Boolean) }
    def broken_linkage? = true

    sig { params(name: String).returns(Formula) }
    def installed_dependant(name)
      installed = formula(name, url: "https://brew.sh/#{name}-2.0")
      installed.prefix.mkpath
      Keg.new(installed.prefix).optlink
      installed
    end

    sig { params(dependants: Formula).void }
    def stub_dependants_of_upgraded_formula(*dependants)
      upgraded = formula("upgraded", tap: Tap.fetch("homebrew", "upgrade-linkage"),
                                     url: "https://brew.sh/upgraded-2.0")
      allow(upgraded).to receive(:runtime_installed_formula_dependents).and_return(dependants)
      allow(FormulaInstaller).to receive(:installed).and_return(Set[upgraded])
    end

    before do
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      stub_dependants_of_upgraded_formula(broken)
      allow(LinkageChecker).to receive(:new)
        .and_return(instance_double(LinkageChecker, broken_library_linkage?: broken_linkage?))
      # Never download or install anything for the dependants that would be reinstalled.
      allow(Homebrew::Install).to receive(:fetch_formulae) { |installers| installers }
      allow(Homebrew::Reinstall).to receive(:reinstall_formula)
    end

    sig { params(dry_run: T::Boolean).returns(T::Array[Formula]) }
    def upgrade_dependents(dry_run: false)
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant], pinned: [], skipped: [])
      described_class.upgrade_dependents(dependants, [], flags: [], dry_run:, prefetched_formula_installers: [])
    end

    it "reinstalls dependants with broken linkage from source", :aggregate_failures do
      expect(Homebrew::Reinstall).to receive(:reinstall_formula)
        .with(have_attributes(formula: broken, formula_installer: have_attributes(build_from_source?: true)))

      expect { upgrade_dependents }.to output(<<~EOS).to_stdout
        ==> Checking for dependents of upgraded formulae...
        ==> Reinstalling 1 dependent with broken linkage from source:
        broken-dependant
      EOS
    end

    it "does not reinstall dependants whose downloads failed" do
      allow(Homebrew::Install).to receive(:fetch_formulae).and_return([])
      expect(Homebrew::Reinstall).not_to receive(:reinstall_formula)

      upgrade_dependents
    end

    it "carries on when a dependant was already reinstalled as a dependency", :aggregate_failures do
      allow(Homebrew::Reinstall).to receive(:reinstall_formula)
        .and_raise(FormulaInstallationAlreadyAttemptedError.new(broken))

      expect { upgrade_dependents }.not_to output.to_stderr
      expect(Homebrew.failed?).to be(false)
    end

    it "dumps a build failure and marks the upgrade as failed", :aggregate_failures do
      error = BuildError.new(broken, "make", [], {})
      allow(Homebrew::Reinstall).to receive(:reinstall_formula).and_raise(error)
      expect(error).to receive(:dump).with(verbose: false)

      upgrade_dependents

      expect(Homebrew.failed?).to be(true)
    end

    it "reports any other failure to reinstall a dependant", :aggregate_failures do
      allow(Homebrew::Reinstall).to receive(:reinstall_formula).and_raise("disk full")

      expect { upgrade_dependents }.to output("Error: disk full\n").to_stderr
      expect(Homebrew.failed?).to be(true)
    end

    it "orders several broken dependants by name" do
      stub_dependants_of_upgraded_formula(broken, installed_dependant("another-broken-dependant"))

      expect { upgrade_dependents }.to output(/^another-broken-dependant, broken-dependant$/).to_stdout
    end

    it "leaves broken dependants that are outdated and pinned alone", :aggregate_failures do
      pinned = [broken, installed_dependant("another-broken-dependant")]
      stub_dependants_of_upgraded_formula(*pinned)
      pinned.each { |pinned_dependant| allow(pinned_dependant).to receive_messages(outdated?: true, pinned?: true) }
      expect(Homebrew::Reinstall).not_to receive(:reinstall_formula)
      error = "Error: Not reinstalling 2 broken and outdated, but pinned dependents:\n" \
              "another-broken-dependant 2.0, broken-dependant 2.0\n"

      expect { upgrade_dependents }
        .to output(error).to_stderr.and output(/^==> No broken dependents to reinstall\.$/).to_stdout
    end

    it "does not check the linkage of dependants that are not installed" do
      FileUtils.rm_r broken.rack
      expect(LinkageChecker).not_to receive(:new)

      upgrade_dependents
    end

    context "without broken linkage" do
      sig { returns(T::Boolean) }
      def broken_linkage? = false

      it "says that no dependants are broken" do
        expect { upgrade_dependents }.to output(/^==> No broken dependents found\.$/).to_stdout
      end

      it "explains that a dry run cannot tell what the upgrade will break" do
        expect { upgrade_dependents(dry_run: true) }
          .to output(/^==> No currently broken dependents found\.$/).to_stdout
          .and output("Warning: If they are broken by the upgrade they will also be upgraded or reinstalled.\n")
          .to_stderr
      end
    end
  end

  describe "::upgrade_dependents with prefetched dependants" do
    sig { returns(FormulaInstaller) }
    subject(:formula_installer) { FormulaInstaller.new(dependant) }

    sig { returns(T::Hash[Symbol, T::Boolean]) }
    let(:options) { { verbose: false, cleanup: false, fetch: false } }

    before { allow(FormulaInstaller).to receive(:installed).and_return(Set.new) }

    sig { params(installers: T::Array[FormulaInstaller]).void }
    def expect_filtered_installers(installers)
      expect(described_class).to receive(:filter_dependent_formula_installers).with([formula_installer])
                                                                              .and_return(installers)
    end

    sig { params(cleanup: T::Boolean).returns(T::Array[Formula]) }
    def upgrade_dependents(cleanup: true)
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant], pinned: [], skipped: [])
      described_class.upgrade_dependents(
        dependants, [], flags: [], prefetched_formula_installers: [formula_installer], cleanup:
      )
    end

    it "installs them without fetching again", :aggregate_failures do
      expect(described_class).not_to receive(:formula_installers)
      expect_filtered_installers([formula_installer])
      expect(described_class).to receive(:upgrade_formulae).with([formula_installer], hash_including(options))
                                                           .and_return([formula_installer])
      expect(upgrade_dependents(cleanup: false)).to eq([dependant])
    end

    context "when primary formulae are installed" do
      sig { returns(Formula) }
      let(:dependant) { Testball.new }

      it "rechecks prefetched dependants", :aggregate_failures do
        expect_filtered_installers([])
        expect(described_class).not_to receive(:upgrade_formulae)
        expect(upgrade_dependents).to be_empty
      end
    end
  end
end
