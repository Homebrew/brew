# typed: strict
# frozen_string_literal: true

require "extend/ENV"
require "cmd/reinstall"
require "cmd/shared_examples/args_parse"
require "cmd/shared_examples/dependant_prefetch"

RSpec.describe Homebrew::Cmd::Reinstall do
  include_context "with dependant prefetch"

  it_behaves_like "parseable arguments"

  test_each([["--cask", "local-caffeine"], ["testball", "local-caffeine"]]) do |names|
    it "rejects --adopt with --force for #{names.join(" ")}" do
      expect { described_class.new(["--adopt", "--force", *names]) }
        .to raise_error(Homebrew::CLI::OptionConflictError)
    end
  end

  it "reports unavailable names via ofail and continues reinstalling", :aggregate_failures do
    error = FormulaOrCaskUnavailableError.new("nonexistent")
    formula = instance_double(Formula, full_name: "testball", pinned?: false)
    allow(formula).to receive(:latest_formula).and_return(formula)

    cmd = described_class.new(["testball", "nonexistent"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return([formula, error])
    expect(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
      .with(["testball", "nonexistent"], type: nil, ask: true)

    expect { cmd.run }
      .to output(/nonexistent/).to_stderr

    expect(Homebrew).to have_failed
  end

  it "does not reinstall a pinned Cask", :aggregate_failures do
    cask = Cask::Cask.new("local-caffeine")
    allow(cask).to receive_messages(pinned?: true, full_name: "local-caffeine")

    cmd = described_class.new(["local-caffeine"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return([cask])
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew.messages).to receive(:display_messages)

    expect(Cask::Reinstall).not_to receive(:reinstall_casks)
    expect { cmd.run }
      .to output(/local-caffeine is pinned\. You must unpin it to reinstall\./).to_stderr
  end

  it "cleans a reinstalled cask before displaying deferred caveats", :aggregate_failures do
    cask = Cask::Cask.new("local-caffeine")
    allow(cask).to receive(:pinned?).and_return(false)
    cmd = described_class.new(["--yes", "local-caffeine"])

    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return([cask])
    expect(Cask::Reinstall).to receive(:reinstall_casks)
      .with(
        cask,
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
      )
      .ordered
      .and_return([cask])
    expect(Homebrew::Cleanup).to receive(:install_clean!)
      .with(formulae: [], casks: [cask])
      .ordered
    expect(Homebrew::Cleanup).to receive(:periodic_clean!).ordered
    expect(Homebrew.messages).to receive(:display_messages)
      .with(force_caveats: true, display_times: false)
      .ordered

    cmd.run
  end

  sig { params(formula: Formula, formula_installer: FormulaInstaller).returns(Homebrew::Reinstall::InstallationContext) }
  def stub_reinstall_context(formula, formula_installer)
    allow(formula).to receive(:latest_formula).and_return(formula)
    reinstall_context = Homebrew::Reinstall::InstallationContext.new(
      formula_installer:,
      formula:,
      keg:               nil,
      options:           Options.create([]),
    )
    allow(Migrator).to receive(:migrate_if_needed)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Reinstall).to receive(:build_install_context).and_return(reinstall_context)
    reinstall_context
  end

  sig { void }
  def stub_reinstall_cleanup
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
    allow(Homebrew::Cleanup).to receive_messages(install_clean!: nil, periodic_clean!: nil)
    allow(Homebrew.messages).to receive(:display_messages)
  end

  it "asks for casks before shared prefetch when reinstalling formulae and casks", :aggregate_failures do
    cmd = described_class.new(["--adopt", "testball", "local-caffeine"])
    formula = prefetch_formula("testball")
    formula_installer = FormulaInstaller.new(formula)
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    cask_installer = instance_double(Cask::Installer)
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])

    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return([formula, cask])
    stub_reinstall_context(formula, formula_installer)
    allow(Homebrew::Install).to receive_messages(
      ask_formulae:            nil,
      enqueue_formulae:        [formula_installer],
      enqueue_cask_installers: [cask_installer],
      fetch_cask_dependencies: nil,
    )
    expect(Cask::Installer).to receive(:new).with(cask, hash_including(adopt: true)).and_return(cask_installer)
    allow(Homebrew::Reinstall).to receive(:reinstall_formula)
    expect(Cask::Reinstall).to receive(:reinstall_casks)
      .with(cask, hash_including(cask_installers: [cask_installer], adopt: true))
      .and_return([cask])
    stub_reinstall_cleanup

    expect(Homebrew::Install).to receive(:ask_casks)
      .with([cask], action: "reinstallation", skip_cask_deps: false)
      .ordered
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(download_queue).to receive(:fetch)
      .with(heading: "Fetching downloads for: testball and local-caffeine")
      .ordered

    cmd.run
  end

  it "starts formula prelude fetches before dependant checks when not asking", :aggregate_failures do
    cmd = described_class.new(["--yes", "testball"])
    formula = prefetch_formula("testball")
    formula_installer = FormulaInstaller.new(formula)
    dependant = prefetch_formula("dependant")
    dependant_installer = FormulaInstaller.new(dependant)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant], pinned: [], skipped: [])

    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return([formula])
    allow(formula).to receive(:pinned?).and_return(false)
    reinstall_context = stub_reinstall_context(formula, formula_installer)
    expect_dependant_prefetch(formula_installer, dependant_installer, dependants)
    expect(Homebrew::Reinstall).to receive(:reinstall_formula).with(reinstall_context).ordered
    expect(Homebrew::Upgrade).to receive(:upgrade_dependents)
      .with(dependants, anything, hash_including(cleanup:                       false,
                                                 prefetched_formula_installers: [dependant_installer]))
      .ordered
      .and_return([dependant])
    expect(Homebrew::Install).to receive(:finish_installation)
      .with(formulae: [formula, dependant], casks: [], display_times: false)
      .ordered

    cmd.run
  end

  it "reinstalls the remaining formulae after one fails", :aggregate_failures do
    cmd = described_class.new(["--yes", "one", "two"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    contexts = %w[one two].map do |name|
      formula = prefetch_formula(name)
      allow(formula).to receive_messages(latest_formula: formula, pinned?: false)
      Homebrew::Reinstall::InstallationContext.new(
        formula_installer: FormulaInstaller.new(formula),
        formula:,
        keg:               nil,
        options:           Options.create([]),
      )
    end

    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks_and_unavailable)
      .with(method: :resolve)
      .and_return(contexts.map(&:formula))
    allow(Migrator).to receive(:migrate_if_needed)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(Homebrew::Reinstall).to receive(:build_install_context).and_return(*contexts)
    allow(Homebrew::Install).to receive(:enqueue_formulae).and_return(contexts.map(&:formula_installer))
    allow(Homebrew::Reinstall).to receive(:reinstall_formula).with(contexts.fetch(0))
                                                             .and_raise("gzip decompression failed")
    stub_reinstall_cleanup

    expect(Homebrew::Reinstall).to receive(:reinstall_formula).with(contexts.fetch(1))

    expect { cmd.run }.to output(/Error: one: gzip decompression failed/).to_stderr
  end

  it "reinstalls a Formula and Cask", :aggregate_failures, :cask, :integration_test do
    formula_name = "testball_bottle"
    formula_prefix = HOMEBREW_CELLAR/formula_name/"0.1"
    formula_bin = formula_prefix/"bin"

    setup_test_formula formula_name, tab_attributes: { installed_on_request: true }
    Keg.new(formula_prefix).link

    expect(formula_bin).not_to exist
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    InstallHelper.stub_cask_installation(cask)

    expect do
      brew "reinstall", "--no-ask", "--appdir=#{Cask::Config::DEFAULT_DIRS_PATHNAMES[:appdir]}", formula_name,
           "local-caffeine", "HOMEBREW_TEST_GENERIC_OS" => "1"
    end
      .to output(/Reinstalling #{formula_name}/).to_stdout
      .and output(/✔︎.*/m).to_stderr
      .and be_a_success
    expect(formula_bin).to exist
  end
end
