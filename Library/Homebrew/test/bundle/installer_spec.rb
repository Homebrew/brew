# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"
require "bundle/installer"
require "trust"
require "formulary"

RSpec.describe Homebrew::Bundle::Installer do
  def formula_entry = Homebrew::Bundle::Dsl::Entry.new(:brew, "mysql")
  def cask_options = { args: {}, full_name: "homebrew/cask/google-chrome" }
  def cask_entry = Homebrew::Bundle::Dsl::Entry.new(:cask, "google-chrome", cask_options)
  let(:flatpak_entry) do
    Homebrew::Bundle::Dsl::Entry.new(:flatpak, "org.gnome.Calculator", { remote: "flathub" })
  end

  before do
    described_class.reset!
    allow(Homebrew::Bundle::Skipper).to receive(:skip?).and_return(false)
    allow(Homebrew::Bundle::Brew).to receive_messages(formula_upgradable?: false, install!: true)
    allow(Homebrew::Bundle::Brew).to receive_messages(formula_installed_and_up_to_date?: false,
                                                      preinstall!:                       true)
    allow(Homebrew::Bundle::Cask).to receive_messages(cask_upgradable?: false, install!: true)
    allow(Homebrew::Bundle::Cask).to receive_messages(cask_installed_and_up_to_date?: false,
                                                      installable_or_upgradable?:     true,
                                                      preinstall!:                    true)
    allow(Homebrew::Bundle::Tap).to receive_messages(preinstall!: true, install!: true, installed_taps: [])
    allow(Formula).to receive(:[]) { |name|
      instance_double(Formula, full_name: name, tap: CoreTap.instance, conflicts: [])
    }
    allow(::Cask::CaskLoader).to receive(:load)
      .and_return(instance_double(::Cask::Cask, full_name: "google-chrome",
                                                tap:       CoreCaskTap.instance))
    # Formula and cask entries share one batched `brew install`, so specs asserting a
    # specific `Bundle.brew` call need the others to fall through to a stub.
    allow(Homebrew::Bundle).to receive(:brew).and_return(true)
    # Entries can name a tap the Brewfile does not, which is otherwise cloned for real.
    allow_any_instance_of(::Tap).to receive(:ensure_installed!)
  end

  it "resets cached package state before installing", :aggregate_failures do
    expect(Homebrew::Bundle::Cask)
      .to receive(:casks).twice.and_return([double(to_s: "stale")], [double(to_s: "google-chrome")])

    expect(Homebrew::Bundle::Cask.cask_names).to eq(["stale"])

    described_class.reset!
    described_class.install!([cask_entry], verbose: false, force: false, quiet: true)
  end

  it "fetches and installs formulae and casks in one `brew install`" do
    expect(Homebrew::Bundle).to receive(:brew)
      .with("install", "--adopt", "homebrew/core/mysql", "homebrew/cask/google-chrome", verbose: false)
      .once
      .and_return(true)

    described_class.install!([formula_entry, cask_entry], quiet: true)
  end

  it "does not run a separate fetch" do
    expect(Homebrew::Bundle).not_to receive(:brew).with("fetch", any_args)

    described_class.install!([formula_entry], quiet: true)
  end

  def expect_install(installer, name, preinstall: true, success: true, **options)
    expect(installer).to receive(:install!)
      .with(name, preinstall:, no_upgrade: false, verbose: false, force: false, **options)
      .and_return(success)
  end

  context "with a missing Flatpak entry" do
    let(:tap_entry) { Homebrew::Bundle::Dsl::Entry.new(:tap, "example/tap") }
    let(:failed_install) do
      output(/flatpak is not installed.*Installing org\.gnome\.Calculator failed\..*1 Brewfile dependency failed to/m)
        .to_stderr
        .and not_to_output(/Using org\.gnome\.Calculator/).to_stdout
    end

    before { allow(Homebrew::Bundle::Flatpak).to receive(:package_manager_executable).and_return(nil) }

    it "reports failure and continues installing the next entry", :aggregate_failures do
      expect(Homebrew::Bundle::Tap).to receive(:preinstall!).with("example/tap", no_upgrade: false, verbose: false)
                                                            .and_return(true)
      expect_install(Homebrew::Bundle::Tap, "example/tap")
      expect { expect(described_class.install!([flatpak_entry, tap_entry], quiet: false)).to be(false) }
        .to failed_install
    end
  end

  describe ".install!" do
    let!(:trusted_formula_entry) { Homebrew::Bundle::Dsl::Entry.new(:brew, "thirdparty/tap/bar", { trusted: true }) }

    before { allow(Homebrew::Bundle::Tap).to receive(:installed_taps).and_return(["thirdparty/tap"]) }

    it "trusts `trusted: true` formulae before loading them", :aggregate_failures do
      expect(Homebrew::Trust).to receive(:trust!).with(:formula, "thirdparty/tap/bar").ordered.and_return(true)
      expect(Formula).to receive(:[]).with("thirdparty/tap/bar")
                                     .ordered
                                     .and_return(instance_double(Formula, full_name: "thirdparty/tap/bar",
                                                                          tap:       Tap.fetch("thirdparty/tap"),
                                                                          conflicts: []))

      described_class.install!([trusted_formula_entry], quiet: true)
    end
  end

  context "with casks marked `trusted: true`" do
    let(:options) { { args: {}, full_name: "thirdparty/tap/baz", trusted: true } }

    let!(:trusted_cask_entry) { Homebrew::Bundle::Dsl::Entry.new(:cask, "baz", options) }

    before { allow(Homebrew::Bundle::Tap).to receive(:installed_taps).and_return(["thirdparty/tap"]) }

    it "trusts them before loading them", :aggregate_failures do
      expect(Homebrew::Trust).to receive(:trust!).with(:cask, "thirdparty/tap/baz").ordered.and_return(true)
      cask = instance_double(::Cask::Cask, full_name: "thirdparty/tap/baz", tap: Tap.fetch("thirdparty/tap"))
      expect(::Cask::CaskLoader).to receive(:load).with("thirdparty/tap/baz").ordered.and_return(cask)
      described_class.install!([trusted_cask_entry], quiet: true)
    end
  end

  it "trusts `trusted: true` taps by name" do
    tap_entry = Homebrew::Bundle::Dsl::Entry.new(:tap, "thirdparty/tap", { trusted: true })

    expect(Homebrew::Trust).to receive(:trust!).with(:tap, "thirdparty/tap").and_return(true)

    described_class.install!([tap_entry], quiet: true)
  end

  it "trusts `trusted: true` taps with a clone target by their remote reference" do
    tap_entry = Homebrew::Bundle::Dsl::Entry.new(
      :tap, "thirdparty/custom", { clone_target: "https://github.com/thirdparty/homebrew-custom", trusted: true }
    )

    expect(Homebrew::Trust).to receive(:trust!).with(:tap, "thirdparty/custom").and_return(true)

    described_class.install!([tap_entry], quiet: true)
  end

  context "with a hash of trusted tap entries" do
    let(:tap_entry) do
      Homebrew::Bundle::Dsl::Entry.new(
        :tap, "thirdparty/tap",
        {
          trusted: {
            formula:  "foo",
            formulae: ["bar"],
            cask:     "baz",
            casks:    ["qux"],
            command:  "hello",
            commands: ["world"],
          },
        }
      )
    end

    let(:trusted_items) do
      [[:formula, "foo"], [:formula, "bar"], [:cask, "baz"], [:cask, "qux"], [:command, "hello"], [:command, "world"]]
    end

    it "trusts each listed item", :aggregate_failures do
      trusted_items.each do |type, name|
        expect(Homebrew::Trust).to receive(:trust!).with(type, "thirdparty/tap/#{name}").and_return(true)
      end
      described_class.install!([tap_entry], quiet: true)
    end
  end

  it "rejects unsupported tap `trusted` hash keys" do
    tap_entry = Homebrew::Bundle::Dsl::Entry.new(:tap, "thirdparty/tap", { trusted: { tap: "foo" } })

    expect { described_class.install!([tap_entry], quiet: true) }
      .to raise_error(UsageError, /Unsupported trusted keys: tap/)
  end

  it "does not trust unqualified `trusted: true` names" do
    trusted_formula_entry = Homebrew::Bundle::Dsl::Entry.new(:brew, "mysql", { trusted: true })

    expect(Homebrew::Bundle::Trust.entries([trusted_formula_entry])).to be_empty
  end

  describe "batched Homebrew installation" do
    let(:second_formula_entry) { Homebrew::Bundle::Dsl::Entry.new(:brew, "redis") }

    before do
      allow(Homebrew::Bundle).to receive(:brew).and_return(true)
    end

    it "installs formulae needing installation in a single `brew install`" do
      expect(Homebrew::Bundle).to receive(:brew)
        .with("install", "homebrew/core/mysql", "homebrew/core/redis", verbose: false)
        .and_return(true)

      described_class.install!([formula_entry, second_formula_entry], quiet: true)
    end

    it "installs and upgrades formulae in a single `brew install`" do
      allow(Homebrew::Bundle::Brew).to receive(:formula_installed?).with("mysql").and_return(false)
      allow(Homebrew::Bundle::Brew).to receive(:formula_installed?).with("redis").and_return(true)

      expect(Homebrew::Bundle).to receive(:brew)
        .with("install", "homebrew/core/mysql", "homebrew/core/redis", verbose: false)
        .and_return(true)

      described_class.install!([formula_entry, second_formula_entry], quiet: true)
    end

    it "counts every entry of a successful batch as installed" do
      expect(described_class.install!([formula_entry, second_formula_entry], quiet: true)).to be(true)
    end

    describe ".install!" do
      before do
        allow(Homebrew::Bundle).to receive(:brew).with("install", any_args).and_return(false)
        allow(Homebrew::Bundle::Brew).to receive(:formula_installed_and_up_to_date?).with("mysql", no_upgrade: false)
                                                                                    .and_return(true)
        allow(Homebrew::Bundle::Brew).to receive(:formula_installed_and_up_to_date?).with("redis", no_upgrade: false)
                                                                                    .and_return(false)
      end

      it "attributes a failed batch to the entries that are not installed afterwards", :aggregate_failures do
        expect do
          expect(described_class.install!([formula_entry, second_formula_entry], quiet: true))
            .to be(false)
        end.to output(/Installing redis failed\./).to_stderr
      end
    end

    context "when a failed batch leaves every entry installed" do
      before do
        allow(Homebrew::Bundle).to receive(:brew).with("install", any_args).and_return(false)
        allow(Homebrew::Bundle::Brew).to receive(:formula_installed_and_up_to_date?).and_return(true)
      end

      it "counts the batch as failed", :aggregate_failures do
        expect do
          expect(described_class.install!([formula_entry, second_formula_entry], quiet: true)).to be(false)
        end.to output(/1 Brewfile dependency failed to install\./).to_stderr
      end
    end

    it "refreshes the cached view of what is installed before finishing each entry", :aggregate_failures do
      expect(Homebrew::Bundle::Brew).to receive(:reset!).and_call_original.ordered
      options = { preinstall: false, no_upgrade: false, verbose: false, force: false }
      expect(Homebrew::Bundle::Brew).to receive(:install!).with("mysql", **options).ordered.and_return(true)
      described_class.install!([formula_entry], quiet: true)
    end

    it "keeps an entry carrying options out of the batch", :aggregate_failures do
      service_entry = Homebrew::Bundle::Dsl::Entry.new(:brew, "redis", { restart_service: :changed })
      expect_brew "install", "homebrew/core/mysql"
      expect_install(Homebrew::Bundle::Brew, "redis", restart_service: :changed)
      described_class.install!([formula_entry, service_entry], quiet: true)
    end

    context "with an unloadable formula" do
      before { allow(Formula).to receive(:[]).with("mysql").and_raise(FormulaUnavailableError, "mysql") }

      it "keeps it out of the batch", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:brew).with("install", any_args)
        expect(Homebrew::Bundle::Brew).to receive(:install!)
          .with("mysql", preinstall: true, no_upgrade: false, verbose: false, force: false)
          .and_return(true)

        described_class.install!([formula_entry], quiet: true)
      end
    end

    shared_context "with formula conflicts" do
      let(:conflicting_formula) do
        formula("mysql", tap: CoreTap.instance) do
          T.bind(self, T.class_of(Formula))
          url "mysql-1.0"
          conflicts_with "mysql@8.4"
        end
      end

      let(:unrelated_formula) do
        formula("redis", tap: CoreTap.instance) do
          T.bind(self, T.class_of(Formula))
          url "redis-1.0"
        end
      end

      before do
        Homebrew::Bundle::Brew.reset!
        allow(Formula).to receive(:installed).and_return([])
        allow(Formula).to receive(:[]).with("mysql").and_return(conflicting_formula)
        allow(Formula).to receive(:[]).with("redis").and_return(unrelated_formula)
        allow(Homebrew::Bundle::Brew).to receive(:install!).and_call_original
      end
    end

    context "with formula conflicts" do
      include_context "with formula conflicts"

      let(:requested_formula) { formula("mysql@8.4", tap: CoreTap.instance, url: "mysql-8.4") }

      it "batches a formula whose conflicts are neither installed nor requested" do
        expect(Homebrew::Bundle).to receive(:brew)
          .with("install", "homebrew/core/mysql", "homebrew/core/redis", verbose: false)
          .and_return(true)

        described_class.install!([formula_entry, second_formula_entry], quiet: true)
      end

      it "keeps batching when an unrelated formula has install arguments" do
        entry_with_args = Homebrew::Bundle::Dsl::Entry.new(:brew, "redis", { args: ["build-from-source"] })

        expect(Homebrew::Bundle).to receive(:brew)
          .with("install", "homebrew/core/mysql", verbose: false)
          .and_return(true)

        described_class.install!([formula_entry, entry_with_args], quiet: true)
      end

      it "unlinks installed conflicts before installing a formula", :aggregate_failures do
        (HOMEBREW_CELLAR/"mysql@8.4/8.4").mkpath
        expect_brew "unlink", "mysql@8.4"
        expect_brew "install", "--formula", "mysql"
        described_class.install!([formula_entry], quiet: true)
      end

      it "unlinks a conflicting formula requested through an alias before installing a formula",
         :aggregate_failures do
        allow(Formula).to receive(:[]).with("mysql-lts").and_return(requested_formula)
        expect_brew("install", "homebrew/core/mysql@8.4") { requested_formula.prefix.mkpath }
        expect_brew "unlink", "mysql@8.4"
        expect_brew "install", "--formula", "mysql"
        described_class.install!([Homebrew::Bundle::Dsl::Entry.new(:brew, "mysql-lts"), formula_entry], quiet: true)
      end
    end

    context "with formula conflicts when checking multiple formulae for conflicts" do
      include_context "with formula conflicts"

      let(:second_formula) do
        formula("redis", tap: CoreTap.instance) do
          T.bind(self, T.class_of(Formula))
          url "redis-1.0"
          conflicts_with "valkey"
        end
      end

      it "expands dependencies once" do
        allow(Formula).to receive(:[]).with("redis").and_return(second_formula)

        expect(described_class).to receive(:formula_names_with_dependencies).once.and_call_original

        described_class.install!([formula_entry, second_formula_entry], quiet: true)
      end
    end

    def expect_brew(*args, success: true)
      expect(Homebrew::Bundle).to receive(:brew).with(*args, verbose: false).ordered do
        yield if block_given?
        success
      end
    end

    shared_context "with conflicts introduced by dependencies" do
      let(:conflicting_formula) do
        formula("ctags", tap: CoreTap.instance) do
          T.bind(self, T.class_of(Formula))
          url "ctags-1.0"
          conflicts_with "universal-ctags"
        end
      end
      let(:dependency_formula) do
        formula("universal-ctags", url: "universal-ctags-1.0")
      end

      before do
        Homebrew::Bundle::Brew.reset!
        allow(Formula).to receive(:installed).and_return([])
        allow(Formula).to receive(:[]).with("ctags").and_return(conflicting_formula)
        allow(Homebrew::Bundle::Brew).to receive(:install!).and_call_original
      end

      def expect_ctags_install(*args)
        expect(Homebrew::Bundle).to receive(:brew).with("install", *args, verbose: false)
                                                  .ordered do
          dependency_formula.prefix.mkpath
          true
        end
        expect(Homebrew::Bundle).to receive(:brew).with("unlink", "universal-ctags", verbose: false)
                                                  .ordered
                                                  .and_return(true)
        expect(Homebrew::Bundle).to receive(:brew).with("install", "--formula", "ctags", verbose: false)
                                                  .ordered
                                                  .and_return(true)
      end
    end

    context "with transitive optional dependencies" do
      include_context "with conflicts introduced by dependencies"

      before do
        requested_formula = formula("ctags-lsp", tap: CoreTap.instance, url: "ctags-lsp-1.0") do
          T.bind(self, T.class_of(Formula))
          depends_on "backend"
        end
        stub_formula_loader(formula("backend", url: "backend-1.0") do
          T.bind(self, T.class_of(Formula))
          depends_on "universal-ctags" => :optional
        end)
        stub_formula_loader(dependency_formula)
        allow(Formula).to receive(:[]).with("ctags-lsp").and_return(requested_formula)
      end

      it "unlinks conflicts", :aggregate_failures do
        expect_ctags_install("homebrew/core/ctags-lsp")

        described_class.install!([
          Homebrew::Bundle::Dsl::Entry.new(:brew, "ctags-lsp"),
          Homebrew::Bundle::Dsl::Entry.new(:brew, "ctags"),
        ], quiet: true)
      end
    end

    context "with a conflict introduced by a cask" do
      include_context "with conflicts introduced by dependencies"

      let!(:requested_cask) do
        ::Cask::Cask.new("editor", tap: CoreCaskTap.instance) do
          version "1.0"
          url "https://example.com/editor.zip"
          depends_on formula: "universal-ctags"
        end
      end

      it "unlinks conflicts installed by a cask before installing a formula", :aggregate_failures do
        allow(Formula).to receive(:[]).with("universal-ctags").and_return(dependency_formula)
        allow(::Cask::CaskLoader).to receive(:load).with("editor").and_return(requested_cask)

        expect_ctags_install("--adopt", "homebrew/cask/editor")

        described_class.install!([
          Homebrew::Bundle::Dsl::Entry.new(:cask, "editor"),
          Homebrew::Bundle::Dsl::Entry.new(:brew, "ctags"),
        ], quiet: true)
      end
    end

    context "with an up-to-date entry" do
      before { allow(Homebrew::Bundle::Brew).to receive(:preinstall!).with("mysql", any_args).and_return(false) }

      it "finishes it outside the batch", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:brew).with("install", any_args)
        expect(Homebrew::Bundle::Brew).to receive(:install!)
          .with("mysql", preinstall: false, no_upgrade: false, verbose: false, force: false)
          .and_return(true)

        expect { described_class.install!([formula_entry], quiet: false) }.to output(/Using mysql/).to_stdout
      end
    end

    it "batches casks with Homebrew's native download queue", :aggregate_failures do
      expect_brew "install", "--adopt", "homebrew/cask/google-chrome"
      expect_install(Homebrew::Bundle::Cask, "google-chrome", preinstall: false, **cask_options)
      described_class.install!([cask_entry], quiet: true)
    end

    context "with a formula as a cask" do
      let!(:entry) do
        options = { args: {}, full_name: "ambiguous" }
        Homebrew::Bundle::Dsl::Entry.new(:cask, "ambiguous", options)
      end

      before do
        cask = instance_double(::Cask::Cask, full_name: "ambiguous", tap: CoreCaskTap.instance)
        allow(::Cask::CaskLoader).to receive(:load).with("ambiguous").and_return(cask)
      end

      it "installs a cask sharing a token" do
        expect(Homebrew::Bundle).to receive(:brew).with("install", "--adopt", "homebrew/cask/ambiguous",
                                                        verbose: false)
                                                  .and_return(true)

        described_class.install!([entry], quiet: true)
      end
    end

    it "uses the resolved formula name when batching an alias" do
      allow(Formula).to receive(:[]).with("mysql").and_return(instance_double(Formula, full_name: "mysql@9.7",
                                                                                       tap:       CoreTap.instance,
                                                                                       conflicts: []))

      expect(Homebrew::Bundle).to receive(:brew)
        .with("install", "homebrew/core/mysql@9.7", verbose: false)
        .and_return(true)

      described_class.install!([formula_entry], quiet: true)
    end

    context "with a mixed batch" do
      before do
        allow(Formula).to receive(:[]).with("mysql")
                                      .and_return(instance_double(Formula, full_name: "thirdparty/tap/mysql",
                                                                           tap:       Tap.fetch("thirdparty/tap"),
                                                                           conflicts: []))
        allow(::Cask::CaskLoader).to receive(:load)
          .and_return(instance_double(::Cask::Cask, full_name: "thirdparty/tap/google-chrome",
                                                    tap:       Tap.fetch("thirdparty/tap")))
      end

      it "preserves third-party tap names" do
        expect(Homebrew::Bundle).to receive(:brew)
          .with("install", "--adopt", "thirdparty/tap/mysql", "thirdparty/tap/google-chrome", verbose: false)
          .once
          .and_return(true)

        described_class.install!([formula_entry, cask_entry], quiet: true)
      end
    end

    context "with a formula from a different tap" do
      before do
        allow(Homebrew::Bundle::Brew).to receive(:preinstall!).and_call_original
        allow(Homebrew::Bundle::Brew).to receive(:install!).and_call_original
        allow_any_instance_of(Homebrew::Bundle::Brew).to receive_messages(resolve_conflicts!: true, linked?: true,
                                                                          keg_only?: false)
        allow(Keg).to receive(:from_rack).with(HOMEBREW_CELLAR/"mysql").and_return(
          instance_double(Keg, tab: instance_double(Tab, tap: CoreTap.instance)),
        )
        allow(Homebrew::Bundle::Brew).to receive(:installed_formulae).and_return(["mysql"])
      end

      it "reinstalls it outside the batch" do
        expect_brew "reinstall", "--formula", "thirdparty/tap/mysql"
        described_class.install!(
          Homebrew::Bundle::Dsl.new(StringIO.new('brew "thirdparty/tap/mysql"')).entries,
          quiet: true,
        )
      end
    end

    context "with an installed cask from another tap" do
      before do
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([
          instance_double(Cask::Cask, to_s: "google-chrome", tap: CoreCaskTap.instance, pinned?: false),
        ])
        allow(Homebrew::Bundle::Cask).to receive(:preinstall!).and_call_original
        allow(Homebrew::Bundle::Cask).to receive(:install!).and_call_original
      end

      it "reinstalls the cask outside the batch" do
        expect_brew "reinstall", "--cask", "thirdparty/tap/google-chrome", "--adopt"
        described_class.install!(
          Homebrew::Bundle::Dsl.new(StringIO.new('cask "thirdparty/tap/google-chrome"')).entries,
          quiet: true,
        )
      end
    end

    test_each([:brew, :cask]) do |type|
      context "with a tapless #{type}" do
        before do
          if type == :brew
            allow(Formula).to receive(:[])
              .with("local")
              .and_return(instance_double(Formula, full_name: "local", tap: nil, conflicts: []))
          else
            allow(::Cask::CaskLoader)
              .to receive(:load).with("local").and_return(instance_double(::Cask::Cask, full_name: "local", tap: nil))
          end
        end

        it "preserves the name" do
          entry = Homebrew::Bundle::Dsl::Entry.new(type, "local")
          expect_install(Homebrew::Bundle.installable(type), "local")
          described_class.install!([entry], quiet: true)
        end
      end
    end

    def expect_cask_install(name, force:, success:)
      expect(Formulary).not_to receive(:factory)
      expect_brew "install", *(["--force", "--overwrite"] if force), "homebrew/core/mysql"
      expect_brew("install", "--cask", name, force ? "--force" : "--adopt", success:)

      entries = [formula_entry, Homebrew::Bundle::Dsl::Entry.new(:cask, name)]
      expect(described_class.install!(entries, force:, quiet: true)).to be(success)
    end

    test_each(["thirdparty/tap/collision", "collision"].product([false, true])) do |name, force|
      context "when #{name} shares a formula name and force is #{force}" do
        before do
          allow(Homebrew::Bundle::Cask).to receive(:install!).and_call_original
          allow(Homebrew::Bundle::Cask).to receive(:cask_installed?).and_return(false)
          allow(Homebrew::Bundle::Tap).to receive(:installed_taps).and_return(["thirdparty/tap"])
          if name.include?("/")
            tap = Tap.fetch("thirdparty/tap")
            allow(tap).to receive(:formula_dir).and_return(mktmpdir)
            (tap.formula_dir/"collision.rb").write("class WrongClass < Formula; end")
          end
          allow(::Cask::CaskLoader).to receive(:load).with(name)
                                                     .and_return(instance_double(Cask::Cask, full_name: name, tap:))
        end

        it "installs the colliding cask with an explicit type" do
          aggregate_failures do
            expect { expect_cask_install(name, force:, success: true) }
              .not_to output.to_stderr
          end
        end

        it "reports a failed installation of the colliding cask" do
          aggregate_failures do
            expect { expect_cask_install(name, force:, success: false) }
              .to output(/Installing #{name} failed\./).to_stderr
          end
        end
      end
    end

    context "without loading the formula" do
      before do
        tap = Tap.fetch("thirdparty/tap")
        allow(tap).to receive_messages(formula_dir: mktmpdir, alias_dir: mktmpdir)
        (tap.formula_dir/"foo.rb").write("class WrongClass < Formula; end")
        (tap.alias_dir/"google-chrome").make_symlink(tap.formula_dir/"foo.rb")
        allow(::Cask::CaskLoader).to receive(:load)
          .and_return(instance_double(Cask::Cask, full_name: "thirdparty/tap/google-chrome", tap:))
      end

      it "keeps a cask matching a formula alias out of the batch", :aggregate_failures do
        expect(Formulary).not_to receive(:factory)
        expect(Homebrew::Bundle::Cask).to receive(:install!)
          .with("google-chrome", **cask_options, preinstall: true, no_upgrade: false, verbose: false, force: false)
          .and_return(true)

        described_class.install!([cask_entry], quiet: true)
      end
    end

    context "with an explicit type" do
      before do
        tap = Tap.fetch("thirdparty/tap")
        allow(tap).to receive(:cask_dir).and_return(mktmpdir)
        (tap.cask_dir/"collision.rb").write('raise "Do not load this cask"')
        allow(Homebrew::Bundle::Tap).to receive(:installed_taps).and_return([tap.name])
        formula = instance_double(Formula, full_name: "thirdparty/tap/collision", tap:, conflicts: [])
        allow(Formula).to receive(:[]).with("thirdparty/tap/collision").and_return(formula)
        allow(Homebrew::Bundle::Brew).to receive(:install!).and_call_original
        allow(Homebrew::Bundle::Brew).to receive_messages(formula_installed?: false, formulae_by_full_name: nil,
                                                          installed_formulae: [])
      end

      it "installs a formula sharing a cask token", :aggregate_failures do
        expect(::Cask::CaskLoader).not_to receive(:load)
        expect_brew "install", "--formula", "thirdparty/tap/collision"
        expect do
          described_class.install!([Homebrew::Bundle::Dsl::Entry.new(:brew, "thirdparty/tap/collision")], quiet: true)
        end.not_to output.to_stderr
      end
    end

    it "forces formulae and casks in one batch" do
      expect(Homebrew::Bundle).to receive(:brew).with("install", "--force", "--overwrite", "homebrew/core/mysql",
                                                      "homebrew/cask/google-chrome", verbose: false)
                                                .once
                                                .and_return(true)

      described_class.install!([formula_entry, cask_entry], force: true, quiet: true)
    end

    it "finishes installed casks when a mixed batch fails" do
      allow(Homebrew::Bundle).to receive(:brew).with("install", any_args).and_return(false)
      allow(Homebrew::Bundle::Cask).to receive(:cask_installed_and_up_to_date?).and_return(true)

      expect(Homebrew::Bundle::Cask).to receive(:install!)
        .with("google-chrome", **cask_options, preinstall: false, no_upgrade: false, verbose: false, force: false)
        .and_return(true)

      described_class.install!([formula_entry, cask_entry], quiet: true)
    end

    it "attributes a failed batch to casks that are not installed afterwards", :aggregate_failures do
      allow(Homebrew::Bundle).to receive(:brew).with("install", any_args).and_return(false)

      expect do
        expect(described_class.install!([cask_entry], quiet: true)).to be(false)
      end.to output(/Installing google-chrome failed\./).to_stderr
    end

    context "with arguments out of the batch" do
      let(:options) { cask_options.merge(args: { appdir: "/Applications" }) }

      let!(:entry) { Homebrew::Bundle::Dsl::Entry.new(:cask, "google-chrome", options) }

      it "keeps a cask", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:brew).with("install", any_args)
        expect(Homebrew::Bundle::Cask).to receive(:install!)
          .with("google-chrome", **options, preinstall: true, no_upgrade: false, verbose: false, force: false)
          .and_return(true)

        described_class.install!([entry], quiet: true)
      end
    end

    context "with an unloadable cask" do
      before do
        allow(::Cask::CaskLoader).to receive(:load).with("homebrew/cask/google-chrome")
                                                   .and_raise(::Cask::CaskUnavailableError, "google-chrome")
      end

      it "keeps it out of the batch", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:brew).with("install", any_args)
        expect(Homebrew::Bundle::Cask).to receive(:install!)
          .with("google-chrome", **cask_options, preinstall: true, no_upgrade: false, verbose: false, force: false)
          .and_return(true)

        described_class.install!([cask_entry], quiet: true)
      end
    end

    it "preserves upgrades when `HOMEBREW_NO_INSTALL_UPGRADE` is set", :aggregate_failures do
      ENV["HOMEBREW_NO_INSTALL_UPGRADE"] = "1"
      expect_brew("install", "homebrew/core/mysql") do
        expect(ENV.fetch("HOMEBREW_NO_INSTALL_UPGRADE", nil)).to be_nil
      end
      described_class.install!([formula_entry], quiet: true)
    end

    context "with taps in the Brewfile" do
      let(:order) { [] }

      before do
        tap_entry = Homebrew::Bundle::Dsl::Entry.new(:tap, "homebrew/foo")

        allow(Homebrew::Bundle::Tap).to receive(:install!) do |name, **_options|
          order << name
          true
        end
        allow(Homebrew::Bundle).to receive(:brew) do |*args, **_options|
          order << args.first
          true
        end

        described_class.install!([formula_entry, tap_entry], quiet: true)
      end

      it "installs the taps before batching formulae" do
        expect(order).to eq(["homebrew/foo", "install"])
      end
    end
  end

  shared_context "with failing extension entries" do
    let(:failed_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "example-tool") }
    let(:actionable_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "other-tool") }
    let(:independent_batch_entry) { Homebrew::Bundle::Dsl::Entry.new(:cargo, "later-tool") }
    def later_entry = Homebrew::Bundle::Dsl::Entry.new(:krew, "last-tool")
    let(:entries) { [failed_entry, independent_batch_entry, later_entry] }

    def inventory_error
      ErrorDuringExecution.new(["example-tool", "list"], status: 2,
                                                         output: [[:stderr, "inventory unavailable"]])
    end

    before do
      allow(Homebrew::Bundle::Npm).to receive_messages(installed_packages: [], preinstall!: true, install!: true,
                                                       install_batch!: true, reset!: nil)
      allow(Homebrew::Bundle::Cargo).to receive_messages(preinstall!: true, install_batch!: true, reset!: nil)
      allow(Homebrew::Bundle::Krew).to receive_messages(preinstall!: true, install!: true)
    end

    def expect_failure_and_continuation
      expect(Homebrew::Bundle::Cargo).to receive(:install_batch!).with([independent_batch_entry], verbose: false)
      expect(Homebrew::Bundle::Krew).to receive(:install!)
        .with("last-tool", preinstall: true, no_upgrade: false, verbose: false, force: false)

      expect do
        expect(described_class.install!(entries, quiet: true)).to be(false)
      end.to output(
        /Failed to install example-tool:.*inventory unavailable.*1 Brewfile dependency failed to install/m,
      ).to_stderr
    end
  end

  describe "extension installation errors when native batch preparation fails" do
    include_context "with failing extension entries"

    let(:installed_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "installed-tool") }

    before do
      allow(Homebrew::Bundle::Npm).to receive(:preinstall!)
        .with("example-tool", any_args)
        .and_raise(inventory_error)
      allow(Homebrew::Bundle::Npm).to receive(:preinstall!).with("installed-tool", any_args).and_return(false)
    end

    context "with no actionable entries" do
      let(:entries) { [installed_entry, failed_entry, independent_batch_entry, later_entry] }

      it "counts the failed entry without installing the batch" do
        expect(Homebrew::Bundle::Npm).not_to receive(:install_batch!)

        expect_failure_and_continuation
      end
    end

    test_each([true, false]) do |batch_succeeded|
      describe "when the remaining batch succeeds: #{batch_succeeded}" do
        let(:entries) { [installed_entry, failed_entry, actionable_entry, independent_batch_entry, later_entry] }

        it "preserves the preparation failure and installs only actionable entries" do
          expect(Homebrew::Bundle::Npm).to receive(:install_batch!)
            .with([actionable_entry], verbose: false)
            .and_return(batch_succeeded)

          expect_failure_and_continuation
        end
      end
    end
  end

  describe "extension installation errors" do
    include_context "with failing extension entries"

    context "when choosing the installation verb fails" do
      it "reports the failure and continues independent entries" do
        allow(Homebrew::Bundle::Npm).to receive(:installed_packages).and_raise(inventory_error)
        expect(Homebrew::Bundle::Npm).not_to receive(:install_batch!)

        expect_failure_and_continuation
      end
    end

    test_each([:preinstall!, :install!]) do |method|
      describe "when #{method} fails during a native batch retry" do
        let(:entries) { [failed_entry, actionable_entry, independent_batch_entry, later_entry] }

        it "counts the failed retry and continues other retries and entries" do
          allow(Homebrew::Bundle::Npm).to receive(:install_batch!) do
            allow(Homebrew::Bundle::Npm).to receive(method).with("example-tool", any_args).and_raise(inventory_error)
            false
          end
          expect(Homebrew::Bundle::Npm).to receive(:install!)
            .with("other-tool", preinstall: true, no_upgrade: false, verbose: false, force: false)

          expect_failure_and_continuation
        end
      end

      describe "when #{method} fails for a single entry" do
        let(:failed_entry) { Homebrew::Bundle::Dsl::Entry.new(:krew, "example-tool") }

        it "reports the failure and continues independent entries" do
          allow(Homebrew::Bundle::Krew).to receive(method).with("example-tool", any_args).and_raise(inventory_error)

          expect_failure_and_continuation
        end
      end
    end

    test_each([RuntimeError, Errno::EIO]) do |error|
      describe "when inventory raises #{error}" do
        let(:failed_entry) { Homebrew::Bundle::Dsl::Entry.new(:krew, "example-tool") }

        it "reports the failure and continues independent entries" do
          allow(Homebrew::Bundle::Krew).to receive(:preinstall!)
            .with("example-tool", any_args)
            .and_raise(error, "inventory unavailable")

          expect_failure_and_continuation
        end
      end
    end

    test_each([Interrupt, SystemExit].product([:install_verb, :preinstall!, :install!])) do |error, method|
      it "propagates #{error} from #{method}" do
        allow(Homebrew::Bundle::Krew).to receive(method).and_raise(error)

        expect { described_class.install!([later_entry], quiet: true) }.to raise_error(error)
      end
    end
  end

  describe "native extension batches" do
    describe ".install!" do
      let!(:first_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "typescript") }

      let!(:second_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "prettier") }

      it "delegates entries to an extension that registers batch support", :aggregate_failures do
        allow(Homebrew::Bundle::Npm).to receive_messages(preinstall!: true, reset!: nil)

        expect(Homebrew::Bundle::Npm).to receive(:install_batch!).with([first_entry, second_entry], verbose: false)
                                                                 .and_return(true)
        expect(Homebrew::Bundle::Npm).not_to receive(:install!)

        expect(described_class.install!([first_entry, second_entry], quiet: true)).to be(true)
      end
    end

    context "when a native batch fails" do
      let!(:first_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "typescript") }

      let!(:second_entry) { Homebrew::Bundle::Dsl::Entry.new(:npm, "prettier") }

      before do
        allow(Homebrew::Bundle::Npm).to receive(:preinstall!).with("typescript", any_args).and_return(true, false)
        allow(Homebrew::Bundle::Npm).to receive(:preinstall!).with("prettier", any_args).and_return(true, true)
        allow(Homebrew::Bundle::Npm).to receive(:install_batch!).and_return(false)
      end

      it "retries only uninstalled entries", :aggregate_failures do
        expect(Homebrew::Bundle::Npm).not_to receive(:install!).with("typescript", any_args)
        expect_install(Homebrew::Bundle::Npm, "prettier", success: false)
        expect do
          expect(described_class.install!([first_entry, second_entry], quiet: true)).to be(false)
        end.to output(/Installing prettier failed\./).to_stderr
      end
    end
  end

  describe ".tap_dependencies" do
    def installable(cls, name)
      entry = Homebrew::Bundle::Dsl::Entry.new(cls.type, name)
      Homebrew::Bundle::Installer::InstallableEntry.new(entry:, verb: "Installing", cls:, install_name: name)
    end

    def tap_dependencies(entry)
      entries = [installable(Homebrew::Bundle::Tap, "thirdparty/tap"), entry]
      described_class.tap_dependencies(entry, entries:, installed_taps: [])
    end

    it "depends on Brewfile taps for a formula the API does not know" do
      allow(Homebrew::API).to receive_messages(formula_name?: false, formula_aliases: {}, formula_renames: {})

      expect(tap_dependencies(installable(Homebrew::Bundle::Brew, "private-tool"))).to eq(["thirdparty/tap"])
    end

    it "depends on Brewfile taps for a cask the API does not know" do
      allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})

      expect(tap_dependencies(installable(Homebrew::Bundle::Cask, "private-app"))).to eq(["thirdparty/tap"])
    end

    it "depends on Brewfile taps when the API metadata cannot be checked", :aggregate_failures do
      allow(Homebrew::API).to receive(:formula_name?).and_raise("API offline")
      formula = installable(Homebrew::Bundle::Brew, "private-tool")

      expect { expect(tap_dependencies(formula)).to eq(["thirdparty/tap"]) }.to output(<<~EOS).to_stderr
        Warning: Could not check API metadata: API offline
        Treating `private-tool` as dependent on Brewfile taps.
      EOS
    end
  end
end
