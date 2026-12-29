# typed: strict
# frozen_string_literal: true

require "extend/ENV"
require "cmd/reinstall"
require "cmd/shared_examples/args_parse"
require "cmd/shared_examples/dependant_prefetch"

RSpec.describe Homebrew::Cmd::Reinstall do
  sig { returns(Homebrew::DownloadQueue) }
  subject(:queue) do
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
    allow(Homebrew::Cleanup).to receive_messages(install_clean!: nil, periodic_clean!: nil)
    allow(Homebrew.messages).to receive(:display_messages)
    allow(Homebrew::Reinstall).to receive(:reinstall_formula)
    instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
  end

  sig { returns(Cask::Cask) }
  let(:cask) { Cask::Cask.new("local-caffeine") }

  include_context "with dependant prefetch"

  sig {
    params(cmd:   Homebrew::Cmd::Reinstall,
           items: T::Array[T.any(Formula, Cask::Cask, FormulaOrCaskUnavailableError)]).void
  }
  def stub_resolved_items(cmd, items)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return(items)
  end

  it_behaves_like "parseable arguments"

  test_each([["--cask", "local-caffeine"], ["testball", "local-caffeine"]]) do |names|
    it "rejects --adopt with --force for #{names.join(" ")}" do
      expect { described_class.new(["--adopt", "--force", *names]) }
        .to raise_error(Homebrew::CLI::OptionConflictError)
    end
  end

  context "with unavailable names" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    let(:cmd) { described_class.new(["testball", "nonexistent"]) }

    before do
      error = FormulaOrCaskUnavailableError.new("nonexistent")
      formula = instance_double(Formula, full_name: "testball", pinned?: false)
      allow(formula).to receive(:latest_formula).and_return(formula)

      stub_resolved_items(cmd, [formula, error])
    end

    it "reports them via ofail and continues reinstalling", :aggregate_failures do
      expect(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
        .with(["testball", "nonexistent"], type: nil, ask: true)

      expect { cmd.run }.to output(/nonexistent/).to_stderr

      expect(Homebrew).to have_failed
    end
  end

  context "with a pinned cask" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    let(:cmd) { described_class.new(["local-caffeine"]) }

    before do
      allow(cask).to receive_messages(pinned?: true, full_name: "local-caffeine")

      stub_resolved_items(cmd, [cask])
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)
      allow(Homebrew.messages).to receive(:display_messages)
    end

    it "does not reinstall the cask", :aggregate_failures do
      expect(Cask::Reinstall).not_to receive(:reinstall_casks)
      expect { cmd.run }
        .to output(/local-caffeine is pinned\. You must unpin it to reinstall\./).to_stderr
      expect(Homebrew).to have_failed
    end
  end

  context "with a pinned formula" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["testball"]) }

    before do
      queue
      formula = prefetch_formula("testball")
      allow(formula).to receive(:pinned?).and_return(true)
      stub_reinstall_contexts(cmd, formula)
    end

    it "fails without reinstalling the formula", :aggregate_failures do
      expect(Homebrew::Reinstall).not_to receive(:reinstall_formula)
      expect { cmd.run }.to output(/testball is pinned\. You must unpin it to reinstall\./).to_stderr
      expect(Homebrew).to have_failed
    end
  end

  context "when building from source" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["--build-from-source", "testball"]) }

    before do
      queue
      stub_resolved_items(cmd, [])
    end

    it "requires build tools" do
      allow(DevelopmentTools).to receive(:installed?).and_return(false)

      expect { cmd.run }
        .to raise_error(BuildFlagsError, /^  --build-from-source\nrequires build tools, but none are installed\.$/)
    end

    it "warns that it is not supported" do
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
      expect(Homebrew::Install).to receive(:warn_on_build_from_source)

      cmd.run
    end
  end

  context "with a reinstalled cask" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["--yes", "local-caffeine"]) }

    before do
      allow(cask).to receive(:pinned?).and_return(false)
      stub_resolved_items(cmd, [cask])
    end

    sig { returns(T::Hash[Symbol, T.nilable(T::Boolean)]) }
    let(:reinstall_options) do
      {
        binaries:        true,
        verbose:         false,
        force:           false,
        adopt:           false,
        require_sha:     false,
        skip_cask_deps:  false,
        zap:             false,
        skip_prefetch:   false,
        download_queue:  nil,
        cask_installers: nil,
      }
    end

    it "cleans the cask before displaying deferred caveats", :aggregate_failures do
      expect(Cask::Reinstall).to receive(:reinstall_casks).with(cask, **reinstall_options).ordered.and_return([cask])
      expect(Homebrew::Cleanup).to receive(:install_clean!).with(formulae: [], casks: [cask]).ordered
      expect(Homebrew::Cleanup).to receive(:periodic_clean!).ordered
      expect(Homebrew.messages).to receive(:display_messages).with(force_caveats: true, display_times: false).ordered

      cmd.run
    end
  end

  sig { params(formula: Formula).returns(Homebrew::Reinstall::InstallationContext) }
  def installation_context(formula)
    Homebrew::Reinstall::InstallationContext.new(
      formula_installer: FormulaInstaller.new(formula),
      formula:,
      keg:               nil,
      options:           Options.create([]),
    )
  end

  sig { params(cmd: Homebrew::Cmd::Reinstall, formulae: Formula, casks: T::Array[Cask::Cask]).returns(T::Array[Homebrew::Reinstall::InstallationContext]) }
  def stub_reinstall_contexts(cmd, *formulae, casks: [])
    stub_resolved_items(cmd, [*formulae, *casks])
    contexts = formulae.map do |formula|
      allow(formula).to receive(:latest_formula).and_return(formula)
      installation_context(formula)
    end
    allow(Migrator).to receive(:migrate_if_needed)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Reinstall).to receive(:build_install_context).and_return(*contexts)
    allow(Homebrew::Install).to receive(:enqueue_formulae).and_return(contexts.map(&:formula_installer))
    contexts
  end

  context "with formulae and casks to reinstall" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["--adopt", "testball", "local-caffeine"]) }

    sig { returns(Cask::Cask) }
    def cask = cask_installer.cask

    sig { returns(Cask::Installer) }
    let(:cask_installer) do
      instance_double(Cask::Installer, cask: Cask::CaskLoader.from_path(cask_path("local-caffeine")))
    end

    before do
      formula = prefetch_formula("testball")
      queue
      stub_reinstall_contexts(cmd, formula, casks: [cask])
      allow(Homebrew::Install)
        .to receive_messages(ask_formulae: nil, enqueue_cask_installers: [cask_installer],
                             fetch_cask_dependencies: nil)
      allow(Cask::Installer).to receive(:new).and_return(cask_installer)
      allow(Cask::Reinstall).to receive(:reinstall_casks).and_return([cask])
    end

    it "passes the adopting installer to the reinstall", :aggregate_failures do
      expect(Cask::Installer).to receive(:new).with(cask, hash_including(adopt: true)).and_return(cask_installer)
      expect(Cask::Reinstall).to receive(:reinstall_casks)
        .with(cask, hash_including(cask_installers: [cask_installer], adopt: true))
        .and_return([cask])
      cmd.run
    end

    it "asks for casks before shared prefetch", :aggregate_failures do
      expect(Homebrew::Install).to receive(:ask_casks).with([cask], action:         "reinstallation",
                                                                    skip_cask_deps: false).ordered
      expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(queue)
      expect(queue).to receive(:fetch).with(heading: "Fetching downloads for: testball and local-caffeine").ordered

      cmd.run
    end
  end

  context "without prompting" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["--yes", "testball"]) }

    sig { returns(Homebrew::Reinstall::InstallationContext) }
    let(:reinstall_context) do
      test_formula = prefetch_formula("testball")
      allow(test_formula).to receive(:pinned?).and_return(false)
      stub_reinstall_contexts(cmd, test_formula).fetch(0)
    end

    it "starts formula prelude fetches before dependant checks", :aggregate_failures do
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant_installer.formula], pinned: [],
                                                     skipped: [])
      expect_dependant_prefetch(reinstall_context.formula_installer, dependant_installer, dependants)
      expect(Homebrew::Reinstall).to receive(:reinstall_formula).with(reinstall_context).ordered
      expect_dependant_upgrade(dependants, dependant_installer, reinstall_context.formula_installer.formula)

      cmd.run
    end

    it "shuts down the download queue when checking dependants is interrupted", :aggregate_failures do
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(queue)
      allow(Homebrew::Install).to receive(:prelude_fetch_formulae).and_return([reinstall_context.formula_installer])
      allow(Homebrew::Upgrade).to receive(:dependants).and_raise(Interrupt)
      expect(queue).to receive(:shutdown)

      expect { cmd.run }.to raise_error(Interrupt)
    end
  end

  context "with a failed formula" do
    sig { returns(Homebrew::Cmd::Reinstall) }
    subject(:cmd) { described_class.new(["--yes", "one", "two"]) }

    sig { returns(T::Array[Homebrew::Reinstall::InstallationContext]) }
    let(:contexts) do
      formulae = %w[one two].map { |name| prefetch_formula(name) }
      formulae.each { |formula| allow(formula).to receive(:pinned?).and_return(false) }
      stub_reinstall_contexts(cmd, *formulae)
    end

    before do
      queue
      contexts
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(queue)
      allow(Homebrew::Reinstall).to receive(:reinstall_formula).with(contexts.fetch(0))
                                                               .and_raise("gzip decompression failed")
    end

    it "reinstalls the remaining formulae", :aggregate_failures do
      expect(Homebrew::Reinstall).to receive(:reinstall_formula).with(contexts.fetch(1))

      expect { cmd.run }.to output(/Error: one: gzip decompression failed/).to_stderr
    end

    it "stops at a build failure", :aggregate_failures do
      build_error = BuildError.new(contexts.fetch(0).formula, "make", [], {})
      allow(Homebrew::Reinstall).to receive(:reinstall_formula).with(contexts.fetch(0)).and_raise(build_error)
      expect(Homebrew::Reinstall).not_to receive(:reinstall_formula).with(contexts.fetch(1))

      expect { cmd.run }.to raise_error(build_error)
    end
  end

  context "with a linked formula and an installed cask" do
    sig { returns(String) }
    def formula_name = "testball_bottle"

    sig { returns(Pathname) }
    def formula_prefix = HOMEBREW_CELLAR/formula_name/"0.1"

    sig { returns(Pathname) }
    def formula_bin = formula_prefix/"bin"

    before do
      setup_test_formula formula_name, tab_attributes: { installed_on_request: true }
      Keg.new(formula_prefix).link
      InstallHelper.stub_cask_installation(Cask::CaskLoader.from_path(cask_path("local-caffeine")))
    end

    sig { returns(T::Array[String]) }
    let(:reinstall_args) do
      ["--no-ask", "--appdir=#{Cask::Config::DEFAULT_DIRS_PATHNAMES[:appdir]}", formula_name, "local-caffeine"]
    end

    it "reinstalls both", :aggregate_failures, :cask, :integration_test do
      expect(formula_bin).not_to exist
      expect { brew "reinstall", *reinstall_args, "HOMEBREW_TEST_GENERIC_OS" => "1" }
        .to output(/Reinstalling #{formula_name}/).to_stdout.and output(/✔︎.*/m).to_stderr.and be_a_success
      expect(formula_bin).to exist
    end
  end

  it "uses the prefetched installers for a mixed reinstall" do
    expect(Cask::Reinstall).to receive(:reinstall_casks)
      .with(cask, hash_including(skip_prefetch: true, cask_installers: []))
      .and_return([])
    fetched = Homebrew::Install::FetchResult.new(formula_installers: [], dependent_formula_installers: [],
                                                 cask_installers: [])
    described_class.new(["foo"]).reinstall_casks([cask], fetched)
  end

  it "fails instead of raising when a cask cannot be reinstalled", :aggregate_failures do
    allow(Cask::Reinstall).to receive(:reinstall_casks).and_raise("reinstall failed")

    expect do
      expect(described_class.new(["foo"]).reinstall_casks([cask], nil)).to eq([])
    end.to output("Error: reinstall failed\n").to_stderr
  end
end
