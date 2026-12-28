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
  end

  describe "::upgrade_formulae" do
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

      it "groups dependencies across upgrades" do
        allow(Homebrew::Cleanup).to receive(:install_cleanup_formulae).and_return([])
        dependency_summary = { install: [], upgrade: [] }
        described_class.upgrade_formulae(formula_installers, dry_run: true, dependency_summary:)

        expect do
          Homebrew::Install.print_dry_run_dependency_summary(dependency_summary)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 dependency:
          fresh-dependency      2.0
          ==> Would upgrade 1 dependency:
          installed-dependency  1.0 -> 2.0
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
      expect(described_class).to receive(:upgrade_formulae).with([formula_installer], **options)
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
