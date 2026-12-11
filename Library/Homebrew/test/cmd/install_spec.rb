# typed: true
# frozen_string_literal: true

require "cmd/install"
require "help"
require "install"
require "missing_formula"
require "search"
require "cask/installer"
require "cask/upgrade"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::InstallCmd do
  include FileUtils

  it_behaves_like "parseable arguments"

  describe "#check_build_flags" do
    let(:test_formula) { instance_double(Formula, bottled?: true) }

    before do
      allow(DevelopmentTools).to receive(:installed?).and_return(false)
      allow(Homebrew::EnvConfig).to receive(:developer?).and_return(false)
    end

    it "allows bottle installation without development tools" do
      command = described_class.new(["testball"])

      expect { command.check_build_flags([test_formula]) }.not_to raise_error
    end

    it "warns non-developers for each source-build flag" do
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
      allow(Homebrew::Diagnostic).to receive(:support_tiers).and_return([])
      flags = %w[-s --HEAD --build-bottle]

      expect do
        flags.each do |flag|
          described_class.new([flag, "testball"]).check_build_flags([test_formula])
        end
      end.to output("Warning: building from source is not supported!\n" * flags.length).to_stderr
         .and change(Homebrew::Diagnostic, :support_tiers).from([]).to([3, 3, 3])
    end

    it "does not warn developers requesting a source or bottle build" do
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
      allow(Homebrew::EnvConfig).to receive(:developer?).and_return(true)
      expect do
        %w[-s --build-bottle].each do |flag|
          described_class.new([flag, "testball"]).check_build_flags([test_formula])
        end
      end.to output("").to_stderr.and output("").to_stdout
    end

    it "does not warn for a default installation" do
      allow(DevelopmentTools).to receive(:installed?).and_return(true)

      command = described_class.new(["testball"])
      expect { command.check_build_flags([test_formula]) }.to output("").to_stderr.and output("").to_stdout
    end

    it "reports all flags requiring missing development tools" do
      command = described_class.new(["--HEAD", "--build-from-source", "testball"])

      expect { command.check_build_flags([test_formula]) }
        .to raise_error(BuildFlagsError, /--HEAD, --build-from-source/)
    end

    it "suggests bottle installation when all formulae have bottles" do
      command = described_class.new(["--build-bottle", "testball"])

      expect { command.check_build_flags([test_formula]) }
        .to raise_error(BuildFlagsError, /remove the flag to attempt bottle installation/)
    end

    it "does not suggest bottles when a formula has none" do
      allow(test_formula).to receive(:bottled?).and_return(false)
      command = described_class.new(["--build-from-source", "testball"])

      expect { command.check_build_flags([test_formula]) }
        .to raise_error(BuildFlagsError, /\A(?!.*attempt bottle installation).*/m)
    end
  end

  it "defers full installers and the cask implementation at command load" do
    stdout, stderr, status = Open3.capture3(
      *HOMEBREW_RUBY_EXEC_ARGS,
      "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
      "-rglobal", "-rcmd/install",
      "-e", <<~RUBY
        deferred = %w[cask/cask.rb formula_installer.rb install.rb].map { |path| HOMEBREW_LIBRARY_PATH/path }
        puts $LOADED_FEATURES & deferred.map(&:to_s)
      RUBY
    )

    expect([stdout, stderr, status.success?]).to eq(["", "", true])
  end

  it "separates new formulae from upgrades when asking" do
    added = formula("added") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/added-1.0.tar.gz"
    end
    changed = formula("changed") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/changed-2.0.tar.gz"
    end
    (changed.rack/"1.0_1").mkpath
    tab = Tab.empty
    tab.tabfile = changed.rack/"1.0_1"/AbstractTab::FILENAME
    tab.write
    added_installer = FormulaInstaller.new(added)
    changed_installer = FormulaInstaller.new(changed)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(added_installer).to receive(:compute_dependencies).and_return([])
    allow(changed_installer).to receive(:compute_dependencies).and_return([])

    expect do
      Homebrew::Install.ask_formulae(
        [changed_installer, added_installer],
        dependants,
        prompt: false,
      )
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 formula:
      added 1.0
      ==> Would upgrade 1 formula:
      changed 1.0_1 -> 2.0
      ==> 2 homebrew/core formulae that would build from source
      changed
      added
    EOS
  end

  test_each(%w[installation reinstallation]) do |action|
    it "skips the #{action} plan and prompt for only requested formulae" do
      formula = formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
      end
      formula_installer = FormulaInstaller.new(formula)
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

      allow(formula_installer).to receive(:compute_dependencies).and_return([])
      expect(Homebrew::Install).not_to receive(:ask_input)

      expect do
        Homebrew::Install.ask_formulae(
          [formula_installer],
          dependants,
          action:,
        )
      end.not_to output.to_stdout
    end
  end

  it "does not list ignored formula dependencies when asking" do
    dependency = formula("dependency") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/dependency-1.0.tar.gz"
    end
    formula = formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-0.1.tar.gz"
      depends_on dependency.name.to_s
    end
    formula_installer = FormulaInstaller.new(formula, ignore_deps: true)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    expect(formula_installer).not_to receive(:compute_dependencies)
    expect(Homebrew::Install).not_to receive(:ask_input)

    expect do
      Homebrew::Install.ask_formulae([formula_installer], dependants)
    end.not_to output.to_stdout
  end

  it "uses the requested action when asking for formulae with dependencies" do
    formula = formula("changed") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/changed-2.0.tar.gz"
    end
    dependency = formula("dependency") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/dependency-1.0.tar.gz"
    end
    formula_installer = FormulaInstaller.new(formula)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(formula_installer).to receive(:compute_dependencies)
      .and_return([instance_double(Dependency, to_formula: dependency)])
    expect(Homebrew::Install).to receive(:ask_input).with(action: "upgrade")

    expect do
      Homebrew::Install.ask_formulae(
        [formula_installer],
        dependants,
        action: "upgrade",
      )
    end.to output(<<~EOS).to_stdout
      ==> Would upgrade 1 formula:
      changed 2.0
      ==> Would install 1 dependency for changed:
      dependency 1.0
      ==> 2 homebrew/core formulae that would build from source
      changed
      dependency
    EOS
  end

  it "groups an installed dependency under the upgrade header in the dry-run plan" do
    formula = formula("changed") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/changed-2.0.tar.gz"
    end
    dependency = formula("dependency") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/dependency-1.0.tar.gz"
    end
    allow(dependency).to receive(:any_version_installed?).and_return(true)
    formula_installer = FormulaInstaller.new(formula)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(formula_installer).to receive(:compute_dependencies)
      .and_return([instance_double(Dependency, to_formula: dependency)])
    allow(Homebrew::Install).to receive(:ask_input)

    expect do
      Homebrew::Install.ask_formulae([formula_installer], dependants)
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 formula:
      changed 2.0
      ==> Would upgrade 1 dependency for changed:
      dependency 1.0
      ==> 2 homebrew/core formulae that would build from source
      changed
      dependency
    EOS
  end

  it "prompts again for return ask input" do
    ["\r", "\n"].each do |input|
      allow($stdin).to receive(:tty?).and_return(true)
      allow($stdin).to receive(:getch).and_return(input, "n")
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect do
        Homebrew::Install.ask(action: "upgrade")
      end.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output(<<~EOS).to_stdout
          ==> Do you want to proceed with the upgrade? [y/n]
          Invalid input. Please press 'y' to proceed, or 'n' to abort.
        EOS
    end
  end

  it "accepts single character ask input" do
    %w[y Y].each do |input|
      allow($stdin).to receive_messages(getch: input, tty?: true)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect do
        Homebrew::Install.ask(action: "upgrade")
      end.to output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "declines single character ask input" do
    %w[n N].each do |input|
      allow($stdin).to receive_messages(getch: input, tty?: true)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect do
        Homebrew::Install.ask(action: "upgrade")
      end.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "terminates on ask cancellation input" do
    ["\e", "\u0003", "\u0004"].each do |input|
      allow($stdin).to receive_messages(getch: input, tty?: true)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      expect do
        Homebrew::Install.ask(action: "upgrade")
      end.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "terminates on ask interrupt" do
    allow($stdin).to receive_messages(tty?: true)
    allow($stdin).to receive(:getch).and_raise(Interrupt)
    allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

    expect do
      Homebrew::Install.ask(action: "upgrade")
    end.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
  end

  it "skips ask input without a TTY" do
    allow($stdin).to receive(:tty?).and_return(false)
    expect($stdin).not_to receive(:getch)

    expect { Homebrew::Install.ask(action: "upgrade") }.not_to output.to_stdout
  end

  it "uses shared prompt rules for ask plans" do
    expect([
      Homebrew::Install.ask_prompt_needed?(planned_names: ["fish"], requested_names: ["fish"]),
      Homebrew::Install.ask_prompt_needed?(planned_names: ["fish", "openssl"], requested_names: ["fish"]),
      Homebrew::Install.ask_prompt_needed?(planned_names: ["fish"], requested_names: [], named: false),
      Homebrew::Install.ask_prompt_needed?(planned_names: ["fish"], requested_names: ["fish"], force: true),
      Homebrew::Install.ask_prompt_needed?(planned_names: [], requested_names: [], named: false),
    ]).to eq([false, true, true, true, false])
  end

  it "prints casks when asking", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

    expect do
      Homebrew::Install.ask_casks([cask], prompt: false)
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 cask:
      local-caffeine
    EOS
  end

  context "with only requested casks", :cask do
    test_each(%w[installation reinstallation]) do |action|
      it "skips the #{action} plan and prompt" do
        cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

        expect(Homebrew::Install).not_to receive(:ask_input)

        expect { Homebrew::Install.ask_casks([cask], action:) }.not_to output.to_stdout
      end
    end
  end

  it "prompts when asking for casks with dependencies", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    dependency = instance_double(Dependency, installed?: false, name: "unar")
    cask_dependent = instance_double(CaskDependent)

    allow(CaskDependent).to receive(:new)
      .with(cask)
      .and_return(cask_dependent)
    allow(cask_dependent).to receive(:runtime_dependencies).and_return([dependency])
    expect(Homebrew::Install).to receive(:ask_input).with(action: "installation")

    expect do
      Homebrew::Install.ask_casks([cask])
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 cask:
      local-caffeine
      ==> Would install 1 dependency for local-caffeine:
      unar
    EOS
  end

  it "does not read installed formula metadata for cask dependency dry-run plans", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    dependency = instance_double(Dependency, installed?: false, name: "ripgrep")
    cask_dependent = instance_double(CaskDependent)

    allow(CaskDependent).to receive(:new)
      .with(cask)
      .and_return(cask_dependent)
    expect(cask_dependent).to receive(:runtime_dependencies)
      .with(read_from_tab: false, undeclared: false)
      .and_return([dependency])

    expect do
      Homebrew::Install.ask_casks([cask], prompt: false)
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 cask:
      local-caffeine
      ==> Would install 1 dependency for local-caffeine:
      ripgrep
    EOS
  end

  it "prompts when asking for casks with cask dependencies", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))

    expect(Homebrew::Install).to receive(:ask_input).with(action: "installation")

    expect do
      Homebrew::Install.ask_casks([cask])
    end.to output(<<~EOS).to_stdout
      ==> Would install 1 cask:
      with-depends-on-cask
      ==> Would install 1 dependency for with-depends-on-cask:
      local-transmission-zip
    EOS
  end

  it "prints a cask reinstallation dry-run plan when asking", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

    expect do
      Homebrew::Install.ask_casks([cask], action: "reinstallation", prompt: false)
    end.to output(<<~EOS).to_stdout
      ==> Would reinstall 1 cask:
      local-caffeine
    EOS
  end

  it "does not prompt when skipped cask dependencies will not be installed", :cask do
    cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))

    expect(Homebrew::Install).not_to receive(:ask_input)

    expect do
      Homebrew::Install.ask_casks([cask], skip_cask_deps: true)
    end.not_to output.to_stdout
  end

  it "prints the install dry-run plan once without asking", :no_api do
    path = Formulary.find_formula_in_tap("onlyball", CoreTap.instance)
    path.dirname.mkpath
    path.write <<~RUBY
      class Onlyball < Formula
        url "https://brew.sh/onlyball-1.0.tar.gz"
      end
    RUBY
    CoreTap.instance.clear_cache
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    expect(Homebrew::Install).not_to receive(:ask_formulae)

    expect { described_class.new(["--formula", "--dry-run", "onlyball"]).run }.to output(<<~EOS).to_stdout
      ==> Would install 1 formula:
      onlyball 1.0
      ==> 1 homebrew/core formula that would build from source
      onlyball
    EOS
  end

  context "with a fully qualified tap package", :no_api, :trust_store do
    let(:tap) { Tap.fetch("preview", "tools") }
    let(:name) { "#{tap.name}/example" }

    before do
      allow(Homebrew).to receive(:running_command).and_return("install")
      tap.formula_dir.mkpath
      (tap.formula_dir/"example.rb").write <<~RUBY
        class Example < Formula
          url "https://brew.sh/example-1.0.tar.gz"
          option "with-extra", "Include extra files"
        end
      RUBY
      tap.cask_dir.mkpath
      (tap.cask_dir/"example.rb").write <<~RUBY
        cask "example" do
          version "1.0"
        end
      RUBY
    end

    after { rm_rf tap.path.parent }

    it "shows the option constraint in usage help without loading or trusting the formula" do
      argv = [name, "--debug-symbols"]
      expect(Formulary).not_to receive(:replace_namespace)

      expect do
        described_class.new(argv)
      rescue Homebrew::CLI::OptionConstraintError => e
        Homebrew::Help.help("install", remaining_args: argv, usage_error: e.message)
      end
        .to raise_error(SystemExit)
        .and output(a_string_including("Usage: brew install",
                                       "`--debug-symbols` cannot be passed without `--build-from-source`.")).to_stderr
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    it "previews the requested name without loading or trusting the formula" do
      expect(Formulary).not_to receive(:replace_namespace)
      expect { described_class.new([name, "--yes", "-n"]).run }
        .to output(/#{name}/).to_stdout.and output(/brew trust --formula #{name}/).to_stderr
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    it "leaves cask trust unchanged during a dry run" do
      expect { described_class.new(["--dry-run", "--cask", name]).run }
        .to output(/#{name}/).to_stdout.and output(/brew trust --cask #{name}/).to_stderr
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    test_each([[], ["--with-extra"]]) do |options|
      it "can decline a first-time install with arguments #{options.inspect} before loading the formula" do
        allow($stdin).to receive_messages(tty?: true, getch: "n")
        allow($stdout).to receive(:tty?).and_return(true)

        expect(Formulary).not_to receive(:replace_namespace)
        expect { described_class.new([name, *options]).run }.to raise_error(SystemExit)
        expect(Homebrew::Trust.trust_file).not_to exist
      end
    end

    it "reads formula-specific options without recording trust during non-interactive parsing" do
      allow($stdin).to receive(:tty?).and_return(false)

      expect(described_class.new([name, "--with-extra"]).args.flags_only).to include("--with-extra")
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    it "lists all requested packages when previewing formula-specific options requires trust" do
      expect(Formulary).not_to receive(:replace_namespace)
      expect { described_class.new(["--yes", name, "--with-extra", "--dry-run", "--", "other"]) }
        .to raise_error(Homebrew::UntrustedTapError, /brew trust --formula #{name}/)
        .and output(<<~EOS).to_stdout
          ==> Requested packages (full plan requires trust)
          #{name}
          other
        EOS
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    it "prints the full plan for a trusted tap without adding an item to the trust store" do
      Homebrew::Trust.trust!(:tap, tap)
      allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)

      expect { described_class.new(["--formula", "-n", name, "--with-extra"]).run }
        .to output(/#{name} 1\.0/).to_stdout
      expect(Homebrew::Trust.trusted_entries(:formula)).to be_empty
    end
  end

  it "installs an explicitly requested tap before resolving a formula" do
    cmd = described_class.new(["user/repo/foo"])
    tap = Tap.fetch("user", "repo")

    allow(Tap).to receive(:with_formula_name).with("user/repo/foo").and_return([tap, "foo"])
    expect(tap).to receive(:ensure_installed!).ordered
    expect(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
      .with(["user/repo/foo"], type: nil, ask: true)
      .ordered
    expect(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false)
                                                             .ordered
                                                             .and_raise(TapFormulaUnavailableError.new(tap, "foo"))

    expect { cmd.run }.to output(/If you trust this tap/).to_stderr

    expect(Homebrew).to have_failed
  end

  it "shuts down the download queue when enqueueing fails" do
    cmd = described_class.new(["--yes", "testball"])
    download_queue = instance_double(Homebrew::DownloadQueue, shutdown: nil)
    allow(Homebrew::Install).to receive(:enqueue_formulae).and_raise("enqueue failed")

    expect(download_queue).to receive(:shutdown)
    expect do
      cmd.fetch_installers([], [], [], [], [], download_queue:, installed_on_request: true)
    end.to raise_error("enqueue failed")
  end

  it "keeps failed formula downloads out of a mixed install after fetching cask dependencies" do
    cmd = described_class.new(["testball", "local-caffeine"])
    formula = formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-1.0.tar.gz"
    end
    installer = FormulaInstaller.new(formula)
    queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [formula.resource])
    cask = Cask::Cask.new("local-caffeine")
    allow(Homebrew::Install).to receive(:enqueue_formulae).and_return([installer])
    allow(Homebrew::Install).to receive(:enqueue_cask_installers) { |installers, **| installers }
    allow(Homebrew::Install).to receive(:fetch_cask_dependencies) do
      allow(queue).to receive(:failed_downloads).and_return([])
    end

    result = cmd.fetch_installers([installer], [], [cask], [], [], download_queue: queue, installed_on_request: true)

    expect(result.formula_installers).to be_empty
  end

  it "does not search unrelated packages for a missing qualified name" do
    cmd = described_class.new(["user/repo/missing"])
    allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
    expect(Homebrew::Search).not_to receive(:search_names)

    cmd.report_missing_package("user/repo/missing", FormulaOrCaskUnavailableError.new("user/repo/missing"))
  end

  it "starts formula prelude fetches before dependant checks when not asking" do
    cmd = described_class.new(["--yes", "testball"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    formula = formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-0.1.tar.gz"
    end
    formula_installer = instance_double(FormulaInstaller, formula:)
    dependant = formula("dependant") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/dependant-0.1.tar.gz"
    end
    dependant_installer = instance_double(FormulaInstaller, formula: dependant)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant], pinned: [], skipped: [])

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([formula])
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Install).to receive_messages(install_formula?: true, formula_installers: [formula_installer])
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(formula_installer).to receive(:download_queue=).with(download_queue).ordered
    expect(formula_installer).to receive(:prelude_fetch).with(no_args).ordered
    expect(Homebrew::Upgrade).to receive(:dependants).ordered.and_return(dependants)
    expect(Homebrew::Upgrade).to receive(:dependent_formula_installers)
      .ordered
      .and_return([dependant_installer])
    expect(Homebrew::Install).to receive(:enqueue_formulae)
      .with([formula_installer, dependant_installer], download_queue:)
      .ordered
      .and_return([formula_installer, dependant_installer])
    expect(download_queue).to receive(:fetch).ordered
    expect(download_queue).to receive(:shutdown).ordered
    expect(Homebrew::Install).to receive(:install_formulae)
      .with([formula_installer], dry_run: false, verbose: false, cleanup: false)
      .ordered
      .and_return([formula])
    expect(Homebrew::Upgrade).to receive(:upgrade_dependents) do |actual_dependants, _, **options|
      expect(actual_dependants).to eq(dependants)
      expect(options).to include(
        cleanup:                       false,
        prefetched_formula_installers: [dependant_installer],
      )
      [dependant]
    end.ordered
    expect(Homebrew::Cleanup).to receive(:install_clean!)
      .with(formulae: [formula, dependant], casks: [])
      .ordered
    expect(Homebrew::Cleanup).to receive(:periodic_clean!).with(dry_run: false).ordered
    expect(Homebrew.messages).to receive(:display_messages)
      .with(force_caveats: true, display_times: false)
      .ordered

    cmd.run
  end

  it "installs what did download after an earlier failure" do
    cmd = described_class.new(["--yes", "testball"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    formula = formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-0.1.tar.gz"
    end
    formula_installer = instance_double(FormulaInstaller, formula:, download_queue: nil, prelude_fetch: nil)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([formula])
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Install).to receive_messages(install_formula?: true, formula_installers: [formula_installer],
                                                 enqueue_formulae: [formula_installer])
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(formula_installer).to receive(:download_queue=)
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew.messages).to receive(:display_messages)
    # A failure earlier in the run (e.g. one download of many) must not stop
    # the packages that are ready from being installed.
    Homebrew.failed = true

    expect(Homebrew::Install).to receive(:install_formulae)
      .with([formula_installer], dry_run: false, verbose: false, cleanup: false)
      .and_return([formula])

    cmd.run
  end

  it "names the cask that failed to install", :cask do
    cmd = described_class.new(["--yes", "local-caffeine"])
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    installer = instance_double(Cask::Installer, cask:)
    allow(installer).to receive(:install).and_raise("uh-oh")

    expect do
      cmd.install_casks([cask], [], [], [installer], [], installed_on_request: true)
    end.to output(/local-caffeine: uh-oh/).to_stderr
  end

  it "reports a failed cask prefetch only once", :cask do
    cmd = described_class.new(["--yes", "--cask", "local-caffeine"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    installer = instance_double(Cask::Installer, cask:, enqueue_downloads: nil, download_failed!: nil)
    error = Cask::CaskError.new("local-caffeine: This cask does not run on macOS versions older than Tahoe.")
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([cask])
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([])
    allow(Cask::Installer).to receive(:new).and_return(installer)
    allow(installer).to receive(:enqueue_downloads).and_raise(error)
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew.messages).to receive(:display_messages)

    expect { cmd.run }.to output(<<~EOS).to_stderr
      Error: local-caffeine: This cask does not run on macOS versions older than Tahoe.
    EOS
  end

  it "downloads and reports a cask whose prefetch failed with another error before installing it", :cask do
    cmd = described_class.new(["--yes", "--cask", "local-caffeine"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    prefetch_installer = instance_double(Cask::Installer, cask:, download_failed!: nil)
    installer = instance_double(Cask::Installer, cask:)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])
    calls = []

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([cask])
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([])
    allow(Cask::Installer).to receive(:new).and_return(prefetch_installer, installer)
    allow(prefetch_installer).to receive(:enqueue_downloads).and_raise(URI::InvalidURIError, "bad URI")
    allow(Homebrew::Install).to receive(:ofail)
    allow(installer).to receive(:download_with_checks) { calls << :download }
    allow(Utils::Analytics).to receive(:report_installs)
    allow(Utils::Analytics).to receive(:report_installs).with(casks: [installer]) { calls << :report }
    allow(installer).to receive(:install) { calls << :install }
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
    allow(Homebrew::Cleanup).to receive_messages(install_clean!: nil, periodic_clean!: nil)
    allow(Homebrew.messages).to receive(:display_messages)

    cmd.run

    expect(calls).to eq([:download, :report, :install])
  end

  it "cleans an installed cask before displaying deferred caveats", :cask do
    cmd = described_class.new(["--yes", "local-caffeine"])
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    installer = instance_double(Cask::Installer, cask:, install: nil, enqueue_downloads: nil,
                                                  enqueue_dependency_downloads: nil)

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([cask])
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([])
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Upgrade).to receive_messages(
      dependants:                   Homebrew::Upgrade::Dependents.new(
        upgradeable: [],
        pinned:      [],
        skipped:     [],
      ),
      dependent_formula_installers: [],
      upgrade_dependents:           [],
    )
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(Cask::Installer).to receive(:new).and_return(installer)

    expect(download_queue).to receive(:fetch)
      .with(heading: "Fetching downloads for: local-caffeine")
      .ordered
    expect(download_queue).to receive(:fetch)
      .with(heading: "Fetching dependency downloads")
      .ordered
    expect(installer).to receive(:install).ordered
    expect(Homebrew::Cleanup).to receive(:install_clean!)
      .with(formulae: [], casks: [cask])
      .ordered
    expect(Homebrew::Cleanup).to receive(:periodic_clean!).with(dry_run: false).ordered
    expect(Homebrew.messages).to receive(:display_messages)
      .with(force_caveats: true, display_times: false)
      .ordered

    cmd.run
  end

  it "drains metadata-only prelude fetches before the dry-run plan when asking" do
    cmd = described_class.new(["testball"])
    downloads = { instance_double(Downloadable) => nil }
    download_queue = instance_double(Homebrew::DownloadQueue, shutdown: nil, failed_downloads: [], downloads:)
    formula = formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-0.1.tar.gz"
    end
    formula_installer = instance_double(FormulaInstaller, formula:)
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([formula])
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
    allow(Homebrew::Install).to receive_messages(install_formula?: true, formula_installers: [formula_installer])
    allow(Homebrew::Install).to receive(:install_formulae).and_return([])
    allow(Homebrew::Upgrade).to receive(:upgrade_dependents).and_return([])
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew.messages).to receive(:display_messages)
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(formula_installer).to receive(:download_queue=).with(download_queue).ordered
    expect(formula_installer).to receive(:prelude_fetch).with(metadata_only: true).ordered
    expect(Homebrew::Upgrade).to receive(:dependants).ordered.and_return(dependants)
    expect(download_queue).to receive(:fetch).ordered
    expect(Homebrew::Install).to receive(:ask_formulae).ordered
    expect(Homebrew::Install).to receive(:enqueue_formulae)
      .with([formula_installer], download_queue:)
      .ordered
      .and_return([formula_installer])
    expect(download_queue).to receive(:fetch).ordered
    expect(download_queue).to receive(:shutdown).ordered

    cmd.run
  end

  it "does not install `homebrew/cask` when a cask remains unavailable" do
    cmd = described_class.new(["foo"])
    cask_tap = CoreCaskTap.instance

    require "search"

    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil, untapped_official_taps: [])
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false)
                                                            .and_raise(FormulaOrCaskUnavailableError.new("foo"))
    allow(cask_tap).to receive(:installed?).and_return(false)
    allow(Homebrew::Search).to receive(:search_names).and_return([[], []])

    expect(cask_tap).not_to receive(:ensure_installed!)

    expect { cmd.run }.to raise_error(SystemExit)

    expect(Homebrew).to have_failed
  end

  context "when installing Formulae" do
    it "installs Formulae and a Cask as dependencies", :cask, :integration_test do
      source_formula_name = "sourceball"
      source_formula_prefix = HOMEBREW_CELLAR/source_formula_name/"0.1"
      bottle_formula_name = "testball_bottle"
      bottle_formula_prefix = HOMEBREW_CELLAR/bottle_formula_name/"0.1"

      setup_test_formula source_formula_name, <<~RUBY
        url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
        sha256 TESTBALL_SHA256

        def install
          (prefix/"built-from-source").write("test")
        end
      RUBY
      setup_test_formula bottle_formula_name, <<~RUBY
        keg_only "test reason"
      RUBY
      appdir = mktmpdir

      expect do
        brew "install", "--dry-run", "--no-ask", "--appdir=#{appdir}", source_formula_name,
             "local-caffeine",
             "HOMEBREW_NO_INSTALL_FROM_API" => "1", "HOMEBREW_TEST_GENERIC_OS" => "1"
      end
        .to output(/Would install 1 cask:.*Would install 1 formula:/m).to_stdout
        .and be_a_success

      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
        expect do
          brew "install", "--yes", "--as-dependency", "--appdir=#{appdir}", source_formula_name, bottle_formula_name,
               "local-caffeine",
               "HOMEBREW_NO_INSTALL_FROM_API" => "1", "HOMEBREW_TEST_GENERIC_OS" => "1"
        end
          .to output(/#{Regexp.escape(source_formula_prefix)}.*#{Regexp.escape(bottle_formula_prefix)}/m).to_stdout
          .and output(/✔︎.*/m).to_stderr
          .and be_a_success
      end
      expect(source_formula_prefix/"built-from-source").to be_a_file
      expect(bottle_formula_prefix/"foo/test").not_to be_a_file
      expect(bottle_formula_prefix/"bin/helloworld").to be_a_file
      expect(HOMEBREW_PREFIX/"bin/helloworld").not_to be_a_file
      expect(appdir/"Caffeine.app").to be_a_directory
      expect([
        Tab.for_keg(source_formula_prefix).installed_on_request,
        Tab.for_keg(bottle_formula_prefix).installed_on_request,
        Cask::CaskLoader.load("local-caffeine").tab.installed_on_request,
      ]).to eq([false, false, false])
    end
  end

  context "when installing HEAD" do
    let(:formula_name) { "testball1" }

    it "installs a HEAD Formula", :integration_test do
      testball1_prefix = HOMEBREW_CELLAR/"testball1/HEAD-d5eb689"
      repo_path = HOMEBREW_CACHE/"repo"
      (repo_path/"bin").mkpath

      repo_path.cd do
        system "git", "-c", "init.defaultBranch=master", "init"
        system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-foo"
        FileUtils.touch "bin/something.bin"
        FileUtils.touch "README"
        system "git", "add", "--all"
        system "git", "commit", "-m", "Initial repo commit"
      end

      setup_test_formula "testball1", <<~RUBY
        version "1.0"

        head "file://#{repo_path}", using: :git

        def install
          prefix.install Dir["*"]
        end
      RUBY

      with_env(HOMEBREW_NO_INSTALL_FROM_API: "1") do
        expect do
          brew "install", "-y", formula_name, "--HEAD",
               "HOMEBREW_DOWNLOAD_CONCURRENCY" => "1",
               "HOMEBREW_NO_INSTALL_FROM_API"  => "1",
               "HOMEBREW_TEST_GENERIC_OS"      => "1"
        end
          .to output(/#{Regexp.escape(testball1_prefix)}/o).to_stdout
          .and output(/Cloning into/).to_stderr
          .and be_a_success
      end
      expect(testball1_prefix/"foo/test").not_to be_a_file
      expect(testball1_prefix/"bin/something.bin").to be_a_file
    end
  end

  context "with cask upgrades", :cask do
    test_each([0, 1, 2]) do |package_count|
      it "prints an install upgrade summary only after #{package_count} completed operations" do
        cmd = described_class.new(["--yes", "codex"])
        download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
        formula = formula("testball_bottle") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball_bottle-0.1.tar.gz"
        end
        formula_installer = instance_double(FormulaInstaller, formula:)
        cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
        installer = instance_double(Cask::Installer, cask:, enqueue_downloads: nil,
                                                      enqueue_dependency_downloads: nil)

        allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
        allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle,
                                                                      warn:   false).and_return([
                                                                        formula, cask
                                                                      ])
        allow(cask).to receive_messages(
          installed?:        true,
          full_name:         "codex",
          installed_version: "0.117.0",
          version:           "0.118.0",
        )
        allow(Cask::Upgrade).to receive(:outdated_casks).and_return([cask])
        allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
        allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
        allow(Homebrew::Install).to receive(:check_cc_argv)
        allow(Homebrew::Install).to receive_messages(
          formula_installers: [formula_installer],
          enqueue_formulae:   [formula_installer],
        )
        allow(formula_installer).to receive(:download_queue=)
        allow(formula_installer).to receive(:prelude_fetch)
        allow(Cask::Installer).to receive(:new).and_return(installer)
        allow(Homebrew::Install).to receive_messages(install_formula?: true, install_formulae: [])
        allow(Homebrew::Upgrade).to receive_messages(
          dependants:         Homebrew::Upgrade::Dependents.new(
            upgradeable: [],
            pinned:      [],
            skipped:     [],
          ),
          upgrade_dependents: [],
        )
        allow(Homebrew::Cleanup).to receive(:periodic_clean!)
        allow(Homebrew.messages).to receive(:display_messages)
        allow(Cask::Upgrade).to receive(:upgrade_casks!) do |*_, **kwargs|
          expect(kwargs[:skip_prefetch]).to be(true)
          expect(kwargs[:show_upgrade_summary]).to be(false)

          package_count.times { |index| Homebrew.messages.package_installed("package-#{index}", 0.0) }
          kwargs[:summary_upgrades]&.push(version_change("codex", "0.117.0", "0.118.0")) if package_count.positive?

          true
        end
        expect(download_queue).to receive(:fetch)
          .with(heading: "Fetching downloads for: testball_bottle and codex")
          .ordered
        expect(download_queue).to receive(:fetch)
          .with(heading: "Fetching dependency downloads")
          .ordered

        expected_summary = if package_count >= 2
          <<~EOS
            ==> Upgraded 1 outdated package:
            codex 0.117.0 -> 0.118.0
          EOS
        else
          ""
        end
        expect { cmd.run }.to output(expected_summary).to_stdout
      end
    end
  end

  context "when installing casks", :cask, :no_api do
    before do
      allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    end

    test_each(%w[2.57 2.61]) do |app_version|
      it "uses the shared upgrade path for an auto-updating app at #{app_version}" do
        cask = Cask::CaskLoader.from_path(cask_path("outdated/auto-updates"))
        InstallHelper.stub_cask_installation(cask)
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: app_version)

        expect { described_class.new(["--yes", "--cask", cask.token]).run }.to change(cask, :installed_version)
          .from("2.57")
          .to("2.61")
      end
    end

    test_each([true, false].product([true, false])) do |as_dependency, prefetch|
      it "installs casks with as_dependency: #{as_dependency} and prefetch: #{prefetch}" do
        allow(Homebrew::Install).to receive(:enqueue_cask_installers).and_return([]) unless prefetch

        described_class.new([
          "--yes", "--cask", ("--as-dependency" if as_dependency), "with-depends-on-cask"
        ].compact).run

        expect([
          Cask::CaskLoader.load("with-depends-on-cask").tab.installed_on_request,
          Cask::CaskLoader.load("local-transmission-zip").installed?,
          Cask::CaskLoader.load("local-transmission-zip").tab.installed_on_request,
        ]).to eq([!as_dependency, true, false])
      end
    end

    test_each([false, true].product([false, true])) do |on_request, outdated|
      it "preserves a cask's on_request: #{on_request} when outdated: #{outdated}" do
        directory = outdated ? "outdated/" : ""
        cask = Cask::CaskLoader.from_path(cask_path("#{directory}local-caffeine"))
        InstallHelper.stub_cask_installation(cask)
        tab = cask.tab
        tab.installed_on_request = on_request
        tab.write

        described_class.new(["--yes", "--cask", "--as-dependency", "local-caffeine"]).run

        Cask::Tab.clear_cache
        expect(Cask::CaskLoader.load("local-caffeine").tab.installed_on_request).to eq(on_request)
      end
    end
  end

  test_each([[false, false, true], [true, false, false], [true, true, true]]) do |as_dependency, on_request, expected|
    it "handles an installed formula with as_dependency: #{as_dependency} and on_request: #{on_request}" do
      installed_formula = formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
      end
      installed_formula.prefix.mkpath
      Keg.new(installed_formula.prefix).optlink
      tab = Tab.create(installed_formula)
      tab.installed_on_request = on_request
      tab.write
      cmd = described_class.new(["--quiet", ("--as-dependency" if as_dependency), "testball"].compact)
      allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([installed_formula])

      cmd.run

      Tab.clear_cache
      expect(Tab.for_keg(installed_formula.prefix).installed_on_request).to eq(expected)
    end
  end
end
