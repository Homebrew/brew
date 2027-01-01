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
require "cmd/shared_examples/dependant_prefetch"

RSpec.describe Homebrew::Cmd::InstallCmd do
  include FileUtils

  include_context "with dependant prefetch"

  before { allow(formula_installer).to receive(:compute_dependencies).and_return([]) }

  let(:formula_installer) do
    formula = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")
    FormulaInstaller.new(formula)
  end

  let(:dependants) { Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []) }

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

    context "for each source-build flag" do
      before do
        allow(DevelopmentTools).to receive(:installed?).and_return(true)
        allow(Homebrew::Diagnostic).to receive(:support_tiers).and_return([])
      end

      it "warns non-developers" do
        flags = %w[-s --HEAD --build-bottle]

        expect do
          flags.each { |flag| described_class.new([flag, "testball"]).check_build_flags([test_formula]) }
        end.to output("Warning: building from source is not supported.\n" * flags.length).to_stderr
           .and change(Homebrew::Diagnostic, :support_tiers).from([]).to([3, 3, 3])
      end
    end

    context "when a developer requests a source or bottle build" do
      before do
        allow(DevelopmentTools).to receive(:installed?).and_return(true)
        allow(Homebrew::EnvConfig).to receive(:developer?).and_return(true)
      end

      it "does not warn" do
        expect do
          %w[-s --build-bottle].each do |flag|
            described_class.new([flag, "testball"]).check_build_flags([test_formula])
          end
        end.to output("").to_stderr.and output("").to_stdout
      end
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

  context "with a freshly loaded command" do
    let(:command_result) do
      Open3.capture3(
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rglobal", "-rcmd/install",
        "-e", <<~RUBY
          deferred = %w[cask/cask.rb formula_installer.rb install.rb].map { |path| HOMEBREW_LIBRARY_PATH/path }
          puts $LOADED_FEATURES & deferred.map(&:to_s)
        RUBY
      )
    end

    it "defers full installers and the cask implementation" do
      stdout, stderr, status = command_result
      expect([stdout, stderr, status.success?]).to eq(["", "", true])
    end
  end

  context "when asking" do
    let!(:added) { formula("added", url: "https://brew.sh/added-1.0.tar.gz") }

    let(:changed) { formula("changed", url: "https://brew.sh/changed-2.0.tar.gz") }

    let(:installers) { [changed, added].map { |f| FormulaInstaller.new(f) } }

    before do
      (changed.rack/"1.0_1").mkpath
      tab = Tab.empty
      tab.tabfile = changed.rack/"1.0_1"/AbstractTab::FILENAME
      tab.write

      installers.each { |installer| allow(installer).to receive(:compute_dependencies).and_return([]) }
    end

    it "separates new formulae from upgrades" do
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

      expect do
        Homebrew::Install.ask_formulae(installers, dependants, prompt: false)
      end.to output(<<~EOS).to_stdout
        ==> Would install 1 formula:
        added    1.0           (from source)
        ==> Would upgrade 1 formula:
        changed  1.0_1 -> 2.0  (from source)
      EOS
    end
  end

  test_each(%w[installation reinstallation]) do |action|
    it "skips the #{action} plan and prompt for only requested formulae" do
      aggregate_failures do
        expect(Homebrew::Install).not_to receive(:ask_input)
        expect { Homebrew::Install.ask_formulae([formula_installer], dependants, action:) }.not_to output.to_stdout
      end
    end
  end

  context "when asking about ignored formula dependencies" do
    let!(:formula_installer) do
      dependency = formula("dependency", url: "https://brew.sh/dependency-1.0.tar.gz")
      formula = formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-0.1.tar.gz"
        depends_on dependency.name.to_s
      end
      FormulaInstaller.new(formula, ignore_deps: true)
    end

    it "omits them from the list", :aggregate_failures do
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])

      expect(formula_installer).not_to receive(:compute_dependencies)
      expect(Homebrew::Install).not_to receive(:ask_input)

      expect { Homebrew::Install.ask_formulae([formula_installer], dependants) }.not_to output.to_stdout
    end
  end

  context "when asking for formulae with dependencies" do
    let!(:test_formula) { formula("changed", url: "https://brew.sh/changed-2.0.tar.gz") }

    let(:formula_installer) { FormulaInstaller.new(test_formula) }

    let(:dependants) { Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []) }

    before do
      dependency = formula("dependency", url: "https://brew.sh/dependency-1.0.tar.gz")
      formula_installer
      dependants

      allow(formula_installer).to receive(:compute_dependencies)
        .and_return([instance_double(Dependency, to_formula: dependency)])
    end

    it "uses the requested action", :aggregate_failures do
      expect(Homebrew::Install).to receive(:ask_input).with(action: "upgrade")

      expect do
        Homebrew::Install.ask_formulae([formula_installer], dependants, action: "upgrade")
      end.to output(<<~EOS).to_stdout
        ==> Would upgrade 1 formula:
        changed     2.0  (from source)
        ==> Would install 1 dependency for changed:
        dependency  1.0  (from source)
      EOS
    end

    context "with an outdated dependent" do
      let(:dependants) do
        dependent = formula("outdated-dependent", url: "https://brew.sh/outdated-dependent-3.0.tar.gz")
        Homebrew::Upgrade::Dependents.new(upgradeable: [dependent], pinned: [], skipped: [])
      end

      it "aligns the dependents with the rest of the plan" do
        ENV["HOMEBREW_NO_ENV_HINTS"] = "1"

        expect do
          Homebrew::Install.ask_formulae([formula_installer], dependants, prompt: false)
        end.to output(<<~EOS).to_stdout
          ==> Would install 1 formula:
          changed             2.0  (from source)
          ==> Would install 1 dependency for changed:
          dependency          1.0  (from source)
          ==> Would upgrade 1 dependent of upgraded formula:
          outdated-dependent  3.0
        EOS
      end
    end
  end

  context "with an installed dependency" do
    let!(:test_formula) { formula("changed", url: "https://brew.sh/changed-2.0.tar.gz") }

    let(:formula_installer) { FormulaInstaller.new(test_formula) }

    let(:dependants) { Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []) }

    before do
      dependency = formula("dependency", url: "https://brew.sh/dependency-1.0.tar.gz")
      allow(dependency).to receive(:any_version_installed?).and_return(true)
      formula_installer
      dependants

      allow(formula_installer).to receive(:compute_dependencies)
        .and_return([instance_double(Dependency, to_formula: dependency)])
      allow(Homebrew::Install).to receive(:ask_input)
    end

    it "groups it under the upgrade header in the dry-run plan" do
      expect do
        Homebrew::Install.ask_formulae([formula_installer], dependants)
      end.to output(<<~EOS).to_stdout
        ==> Would install 1 formula:
        changed     2.0  (from source)
        ==> Would upgrade 1 dependency for changed:
        dependency  1.0  (from source)
      EOS
    end
  end

  def stub_ask_input(*input)
    allow($stdin).to receive(:tty?).and_return(true)
    allow($stdin).to receive(:getch).and_return(*input)
    allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
  end

  def ask_to_upgrade = Homebrew::Install.ask(action: "upgrade")

  it "prompts again for return ask input", :aggregate_failures do
    ["\r", "\n"].each do |input|
      stub_ask_input(input, "n")
      expect { ask_to_upgrade }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output(<<~EOS).to_stdout
          ==> Do you want to proceed with the upgrade? [y/n]
          Invalid input. Please press 'y' to proceed, or 'n' to abort.
        EOS
    end
  end

  test_each(%w[y Y]) do |input|
    it "accepts #{input} at the confirmation prompt" do
      stub_ask_input(input)
      expect { ask_to_upgrade }.to output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "declines single character ask input", :aggregate_failures do
    %w[n N].each do |input|
      stub_ask_input(input)
      expect { ask_to_upgrade }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "terminates on ask cancellation input", :aggregate_failures do
    ["\e", "\u0003", "\u0004"].each do |input|
      stub_ask_input(input)
      expect { ask_to_upgrade }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  context "when the prompt is interrupted" do
    before do
      allow($stdin).to receive_messages(tty?: true)
      allow($stdin).to receive(:getch).and_raise(Interrupt)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    end

    it "terminates the installation", :aggregate_failures do
      expect { Homebrew::Install.ask(action: "upgrade") }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("==> Do you want to proceed with the upgrade? [y/n]\n").to_stdout
    end
  end

  it "skips ask input without a TTY", :aggregate_failures do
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

        aggregate_failures do
          expect(Homebrew::Install).not_to receive(:ask_input)

          expect { Homebrew::Install.ask_casks([cask], action:) }.not_to output.to_stdout
        end
      end
    end
  end

  context "with casks that have dependencies" do
    let!(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    before do
      dependency = instance_double(Dependency, installed?: false, name: "unar")
      cask_dependent = instance_double(CaskDependent)

      allow(CaskDependent).to receive(:new).with(cask).and_return(cask_dependent)
      allow(cask_dependent).to receive(:runtime_dependencies).and_return([dependency])
    end

    it "prompts when asking", :aggregate_failures, :cask do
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
  end

  context "for cask dependency dry-run plans" do
    let!(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let!(:dependency) { instance_double(Dependency, installed?: false, name: "ripgrep") }

    let(:cask_dependent) { instance_double(CaskDependent) }

    before { allow(CaskDependent).to receive(:new).with(cask).and_return(cask_dependent) }

    it "does not read installed formula metadata", :aggregate_failures, :cask do
      expect(cask_dependent).to receive(:runtime_dependencies).with(read_from_tab: false, undeclared: false)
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
  end

  it "prompts when asking for casks with cask dependencies", :aggregate_failures, :cask do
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

  it "does not prompt when skipped cask dependencies will not be installed", :aggregate_failures, :cask do
    cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))

    expect(Homebrew::Install).not_to receive(:ask_input)

    expect do
      Homebrew::Install.ask_casks([cask], skip_cask_deps: true)
    end.not_to output.to_stdout
  end

  context "without asking" do
    before do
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
    end

    it "plans a dry run without running tap code", :no_api do
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      write_test_file(CoreTap.instance.new_formula_path("demo"), <<~RUBY)
        class Demo < Formula
          url "https://example.org/demo-2.0.tar.gz"
          livecheck { raise "unexpected livecheck" }
        end
      RUBY
      expect { described_class.new(["--formula", "--dry-run", "demo"]).run }.to output(/demo 2\.0/).to_stdout
    end

    it "prints the install dry-run plan once", :aggregate_failures, :no_api do
      expect(Homebrew::Install).not_to receive(:ask_formulae)

      expect { described_class.new(["--formula", "--dry-run", "onlyball"]).run }.to output(<<~EOS).to_stdout
        ==> Would install 1 formula:
        onlyball 1.0 (from source)
      EOS
    end
  end

  context "with a fully qualified tap package", :no_api, :trust_store do
    subject(:tap) { Tap.fetch("preview", "tools") }

    def name = "#{tap.name}/example"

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

    context "with --debug-symbols without --build-from-source" do
      let(:argv) { [name, "--debug-symbols"] }

      let(:usage_help) do
        proc do
          described_class.new(argv)
        rescue Homebrew::CLI::OptionConstraintError => e
          Homebrew::Help.help("install", remaining_args: argv, usage_error: e.message)
        end
      end

      let(:constraint) do
        a_string_including("Usage: brew install",
                           "`--debug-symbols` cannot be passed without `--build-from-source`.")
      end

      it "shows usage help without loading or trusting the formula", :aggregate_failures do
        expect(Formulary).not_to receive(:replace_namespace)
        expect(&usage_help).to raise_error(SystemExit).and output(constraint).to_stderr
        expect(Homebrew::Trust.trust_file).not_to exist
      end
    end

    it "previews the requested name without loading or trusting the formula", :aggregate_failures do
      expect(Formulary).not_to receive(:replace_namespace)
      expect { described_class.new([name, "--yes", "-n"]).run }
        .to output(/#{name}/).to_stdout.and output(/brew trust --formula #{name}/).to_stderr
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    it "leaves cask trust unchanged during a dry run", :aggregate_failures do
      expect { described_class.new(["--dry-run", "--cask", name]).run }
        .to output(/#{name}/).to_stdout.and output(/brew trust --cask #{name}/).to_stderr
      expect(Homebrew::Trust.trust_file).not_to exist
    end

    test_each([[], ["--with-extra"]]) do |options|
      context "with arguments #{options.inspect}" do
        before do
          allow($stdin).to receive_messages(tty?: true, getch: "n")
          allow($stdout).to receive(:tty?).and_return(true)
        end

        it "can decline a first-time install before loading the formula" do
          aggregate_failures do
            expect(Formulary).not_to receive(:replace_namespace)
            expect { described_class.new([name, *options]).run }.to raise_error(SystemExit)
            expect(Homebrew::Trust.trust_file).not_to exist
          end
        end
      end
    end

    it "passes a selected formula option to the build" do
      Homebrew::Trust.trust!(:tap, tap)
      command = described_class.new([name, "--with-extra"])
      expect(command.args.named.to_formulae.fetch(0).build.with?("extra")).to be(true)
    end

    it "accepts computed formula options on a trusted installation" do
      Homebrew::Trust.trust!(:tap, tap)
      (tap.formula_dir/"example.rb").write <<~RUBY
        class Example < Formula
          url "https://brew.sh/example-1.0.tar.gz"
          %w[extra other].each { |feature| option "with-\#{feature}" }
        end
      RUBY
      command = described_class.new([name, "--with-extra"])
      expect(command.args.named.to_formulae.fetch(0).build.with?("extra")).to be(true)
    end

    it "never computes formula options for a dry run" do
      Homebrew::Trust.trust!(:tap, tap)
      (tap.formula_dir/"example.rb").write('raise "unexpected option evaluation"')

      expect { described_class.new([name, "--with-extra", "--dry-run"]) }
        .to raise_error(OptionParser::InvalidOption).and output(/Usage/).to_stderr
    end

    it "reads literal options without evaluating unrelated dynamic metadata" do
      Homebrew::Trust.trust!(:tap, tap)
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      (tap.formula_dir/"example.rb").write <<~RUBY
        class Example < Formula
          url "https://brew.sh/example-1.0.tar.gz"
          depends_on ENV.fetch("DEPENDENCY", "foo")
          option "with-extra", "Include extra files"
        end
      RUBY

      expect(described_class.new([name, "--with-extra"]).args.flags_only).to include("--with-extra")
    end

    it "keeps options generated by optional and recommended dependencies when metadata is dynamic" do
      Homebrew::Trust.trust!(:tap, tap)
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      (tap.formula_dir/"example.rb").write <<~RUBY
        class Example < Formula
          desc ENV.fetch("EXAMPLE_DESCRIPTION")
          depends_on "foo" => :optional
          depends_on "bar" => :recommended
        end
      RUBY

      flags = %w[--with-foo --without-bar]
      expect(described_class.new([name, *flags]).args.flags_only).to include(*flags)
    end

    it "keeps a literal option in a bottle without evaluating its Ruby" do
      dir = mktmpdir
      write_test_file(dir/"demo/1.0/.brew/demo.rb", <<~RUBY)
        class Demo < Formula
          desc ENV.fetch("DEMO_DESCRIPTION")
          option "with-extra"
        end
      RUBY
      bottle = dir/"demo--1.0.all.bottle.tar.gz"
      system "tar", "-czf", bottle.to_s, "-C", dir.to_s, "demo/1.0"
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"

      expect(described_class.new([bottle.to_s, "--with-extra"]).args.flags_only).to include("--with-extra")
    end

    it "reads formula-specific options without recording trust during non-interactive parsing" do
      allow($stdin).to receive(:tty?).and_return(false)

      expect([described_class.new([name, "--with-extra"]).args.flags_only, Homebrew::Trust.trust_file])
        .to match([include("--with-extra"), not_to_exist])
    end

    it "lists all requested packages when previewing formula-specific options requires trust", :aggregate_failures do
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

    it "prints the full plan for a trusted tap without adding an item to the trust store", :aggregate_failures do
      Homebrew::Trust.trust!(:tap, tap)
      allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
      allow(Homebrew::Cleanup).to receive(:periodic_clean!)

      expect { described_class.new(["--formula", "-n", name, "--with-extra"]).run }
        .to output(/#{name} 1\.0/).to_stdout
      expect(Homebrew::Trust.trusted_entries(:formula)).to be_empty
    end
  end

  context "with an explicitly requested tap" do
    subject(:cmd) { described_class.new(["user/repo/foo"]) }

    let(:tap) { Tap.fetch("user", "repo") }

    let(:trust_request) do
      receive(:trust_fully_qualified_items!).with(["user/repo/foo"], type: nil, ask: true)
                                            .ordered
    end

    let(:resolution) do
      receive(:to_formulae_and_casks).with(method: :bottle, warn: false)
                                     .ordered
                                     .and_raise(TapFormulaUnavailableError.new(tap, "foo"))
    end

    before { allow(Tap).to receive(:with_formula_name).with("user/repo/foo").and_return([tap, "foo"]) }

    it "installs the tap before resolving the formula", :aggregate_failures do
      expect(tap).to receive(:ensure_installed!).ordered
      expect(Homebrew::Trust).to trust_request
      expect(cmd.args.named).to resolution
      expect { cmd.run }.to output(/If you trust this tap/).to_stderr
      expect(Homebrew).to have_failed
    end
  end

  context "when enqueueing fails" do
    let!(:cmd) { described_class.new(["--yes", "testball"]) }

    let!(:download_queue) { instance_double(Homebrew::DownloadQueue, shutdown: nil) }

    it "shuts down the download queue", :aggregate_failures do
      allow(Homebrew::Install).to receive(:enqueue_formulae).and_raise("enqueue failed")

      expect(download_queue).to receive(:shutdown)
      expect do
        cmd.fetch_installers([], [], [], [], [], download_queue:, installed_on_request: true)
      end.to raise_error("enqueue failed")
    end
  end

  context "with a failed formula download" do
    let(:result) do
      cmd = described_class.new(["testball", "local-caffeine"])
      formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      installer = FormulaInstaller.new(formula)
      queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil,
                                                       failed_downloads: [formula.resource])
      cask = Cask::Cask.new("local-caffeine")
      allow(Homebrew::Install).to receive(:enqueue_formulae).and_return([installer])
      allow(Homebrew::Install).to receive(:enqueue_cask_installers) { |installers, **| installers }
      allow(Homebrew::Install).to receive(:fetch_cask_dependencies) do
        allow(queue).to receive(:failed_downloads).and_return([])
      end

      cmd.fetch_installers([installer], [], [cask], [], [], download_queue: queue, installed_on_request: true)
    end

    it "excludes it from a mixed install after fetching cask dependencies" do
      expect(result.formula_installers).to be_empty
    end
  end

  it "does not search unrelated packages for a missing qualified name" do
    cmd = described_class.new(["user/repo/missing"])
    allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
    expect(Homebrew::Search).not_to receive(:search_names)

    cmd.report_missing_package("user/repo/missing", FormulaOrCaskUnavailableError.new("user/repo/missing"))
  end

  it "explains why a missing formula is unavailable instead of searching for it", :aggregate_failures do
    cmd = described_class.new(["pip"])

    expect(Homebrew::Search).not_to receive(:search_names)
    expect { cmd.report_missing_package("pip", FormulaOrCaskUnavailableError.new("pip")) }
      .to output(/pip is part of the python formula:/).to_stderr
  end

  it "answers a request to install updog", :aggregate_failures do
    cmd = described_class.new(["updog"])

    expect { cmd.report_missing_package("updog", FormulaOrCaskUnavailableError.new("updog")) }
      .to output("Error: What's updog?\n").to_stderr
    expect(Homebrew).to have_failed
  end

  it "searches for the token of an unavailable cask", :aggregate_failures do
    cmd = described_class.new(["--cask", "--dry-run", "missing-cask"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks).and_raise(Cask::CaskUnavailableError.new("missing-cask"))
    allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
    allow(Homebrew::Search).to receive(:search_names).and_return([[], []])

    expect { cmd.run }.to raise_error(SystemExit).and output(/No casks found for missing-cask\./).to_stderr
    expect(Homebrew).to have_failed
  end

  it "reports a formula that cannot be read without searching for it", :aggregate_failures do
    cmd = described_class.new(["--dry-run", "testball"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks)
      .and_raise(FormulaUnreadableError.new("testball", RuntimeError.new("syntax error")))

    expect(Homebrew::Search).not_to receive(:search_names)
    expect { cmd.run }.to output(/Error: testball: syntax error/).to_stderr
    expect(Homebrew).to have_failed
  end

  it "warns that --ignore-dependencies is unsupported" do
    cmd = described_class.new(["--ignore-dependencies", "--dry-run", "testball"])
    allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([formula_installer.formula])
    allow(Homebrew::Install).to receive(:install_formula?).and_return(false)

    expect { cmd.run }
      .to output(/`--ignore-dependencies` is an unsupported Homebrew developer option\./).to_stderr
  end

  it "no longer supports --env" do
    expect { described_class.new(["--env=std", "testball"]).run }
      .to raise_error(MethodDeprecatedError, /`brew install --env`/)
  end

  it "does not plan upgrades of installed casks with HOMEBREW_NO_INSTALL_UPGRADE", :aggregate_failures do
    ENV["HOMEBREW_NO_INSTALL_UPGRADE"] = "1"
    installed_cask = Cask::Cask.new("installed-cask")
    allow(installed_cask).to receive(:installed?).and_return(true)
    new_cask = Cask::Cask.new("new-cask")

    expect(Cask::Upgrade).not_to receive(:outdated_casks)
    expect(described_class.new(["--yes", "local-caffeine"]).plan_cask_installation([installed_cask, new_cask]))
      .to eq([[installed_cask], [new_cask], [], [new_cask]])
  end

  it "reports a failed upgrade of an installed cask", :aggregate_failures do
    ENV.delete("HOMEBREW_NO_INSTALL_UPGRADE")
    allow(Cask::Upgrade).to receive(:upgrade_casks!).and_raise("upgrade failed")
    cmd = described_class.new(["--yes", "local-caffeine"])

    expect { cmd.install_casks([], [instance_double(Cask::Cask)], [], [], [], installed_on_request: true) }
      .to output("Error: upgrade failed\n").to_stderr
    expect(Homebrew).to have_failed
  end

  context "when a preinstall check fails" do
    let(:cmd) { described_class.new(["--yes", "testball"]) }
    let(:download_queue) { instance_double(Homebrew::DownloadQueue) }

    before do
      stub_formula_install(cmd, formula_installer.formula, formula_installer)
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      allow(Homebrew::Install).to receive(:prelude_fetch_formulae).and_return([formula_installer])
      allow(Homebrew::Install).to receive(:perform_preinstall_checks_once).and_raise("preinstall check failed")
    end

    it "shuts down the download queue that had started fetching", :aggregate_failures do
      expect(download_queue).to receive(:shutdown)
      expect { cmd.run }.to raise_error("preinstall check failed")
    end
  end

  context "with a misspelt name that core packages and ones in an untrusted tap resemble" do
    let!(:cmd) { described_class.new(["testbell"]) }

    before do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      cask = Cask::Cask.new("testbelt")
      allow(cask).to receive_messages(deprecated?: false, disabled?: false, incompatible?: false,
                                      supports_linux?: true)
      allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
      allow(Formula).to receive_messages(full_names: %w[testball foo/bar/testball], alias_full_names: [])
      allow(Formulary).to receive(:factory).with("foo/bar/testball").and_raise(Homebrew::UntrustedTapError)
      allow(Formulary).to receive(:factory).with("testball")
                                           .and_return(formula("testball", url: "https://brew.sh/testball-1.0.tar.gz"))
      allow(Tap).to receive(:flat_map).and_return(%w[testbelt foo/bar/testbelt])
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/testbelt").and_raise(Homebrew::UntrustedTapError)
      allow(Cask::CaskLoader).to receive(:load).with("testbelt", any_args).and_return(cask)
    end

    it "suggests only the ones it can load" do
      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          testball

          To install testball, run:
            brew install testball

          ==> Casks
          testbelt

          To install testbelt, run:
            brew install --cask testbelt
        EOS
    end
  end

  context "with a misspelt name that packages in a trusted tap resemble" do
    let!(:cmd) { described_class.new(["testbell"]) }

    before do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      tap = Tap.fetch("foo/bar")
      casks = [Cask::Cask.new("testbelt"), Cask::Cask.new("testbelt", tap:)]
      casks.each do |cask|
        allow(cask).to receive_messages(deprecated?: false, disabled?: false, incompatible?: false,
                                        supports_linux?: true)
      end
      allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
      allow(Formula).to receive_messages(full_names: ["foo/bar/testball"], alias_full_names: ["testball"])
      allow(Formulary).to receive(:factory).with("foo/bar/testball")
                                           .and_return(formula("testball", tap:, url: "https://brew.sh/testball-1.0.tar.gz"))
      allow(Formulary).to receive(:factory).with("testball")
                                           .and_return(formula("testball-cli", url: "https://brew.sh/testball-1.0.tar.gz"))
      allow(Tap).to receive(:flat_map).and_return(%w[testbelt foo/bar/testbelt])
      allow(Cask::CaskLoader).to receive(:load).with("testbelt", any_args).and_return(casks.first)
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/testbelt").and_return(casks.last)
    end

    it "lists the core alias and cask of the same name first and suggests them" do
      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          testball
          foo/bar/testball

          To install testball, run:
            brew install testball

          ==> Casks
          testbelt
          foo/bar/testbelt

          To install testbelt, run:
            brew install --cask testbelt
        EOS
    end

    it "suggests the ones in the tap when core has none" do
      allow(Formula).to receive(:alias_full_names).and_return([])
      allow(Tap).to receive(:flat_map).and_return(["foo/bar/testbelt"])

      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          foo/bar/testball

          To install foo/bar/testball, run:
            brew install foo/bar/testball

          ==> Casks
          foo/bar/testbelt

          To install foo/bar/testbelt, run:
            brew install --cask foo/bar/testbelt
        EOS
    end
  end

  context "with a misspelt name that a formula with a status label resembles, in a terminal" do
    let!(:cmd) { described_class.new(["testbell"]) }
    let(:testball) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }
    let(:testbelt) { Cask::Cask.new("testbelt") }

    before do
      allow(Tty).to receive(:width).and_return(80)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
      allow(Formula).to receive_messages(full_names: ["testball"], alias_full_names: [])
      allow(Formulary).to receive(:factory).with("testball").and_return(testball)
      allow(Formulary).to receive(:factory).with("testbull")
                                           .and_return(formula("testbull", url: "https://brew.sh/testbull-1.0.tar.gz"))
      allow(Tap).to receive(:flat_map).and_return([])
      allow(Cask::CaskLoader).to receive(:load).with("testbelt", any_args).and_return(testbelt)
    end

    it "lists a deprecated formula without suggesting it" do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      allow(testball).to receive(:deprecated?).and_return(true)

      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          testball (deprecated)
        EOS
    end

    it "lists a styled installed formula without suggesting it" do
      ENV["HOMEBREW_COLOR"] = "1"
      allow(testball).to receive(:any_version_installed?).and_return(true)

      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .not_to output(a_string_including("To install")).to_stdout
    end

    it "suggests nothing when the first formula cannot run here" do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      allow(testball).to receive(:incompatible?).and_return(true)
      allow(Formula).to receive(:full_names).and_return(%w[testball testbull])

      expect { cmd.report_missing_package("testb", FormulaOrCaskUnavailableError.new("testb")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          testball (incompatible)                  testbull
        EOS
    end

    it "lists a disabled cask without suggesting it" do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      allow(testbelt).to receive_messages(deprecated?: false, disabled?: true, incompatible?: false,
                                          supports_linux?: true)
      allow(Tap).to receive(:flat_map).and_return(["testbelt"])

      expect { cmd.report_missing_package("testbell", FormulaOrCaskUnavailableError.new("testbell")) }
        .to output(<<~EOS).to_stdout
          ==> Searching for similarly named formulae and casks...
          ==> Formulae
          testball

          To install testball, run:
            brew install testball

          ==> Casks
          testbelt (disabled)
        EOS
    end
  end

  def stub_install_cleanup
    allow(Homebrew::Cleanup).to receive(:periodic_clean!)
    allow(Homebrew.messages).to receive(:display_messages)
  end

  def stub_no_dependants
    dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: [])
    allow(Homebrew::Upgrade).to receive_messages(dependants:, upgrade_dependents: [])
  end

  def stub_cask_install(cmd, cask, download_queue)
    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false).and_return([cask])
    allow(Cask::Upgrade).to receive(:outdated_casks).and_return([])
    allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
    allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
    allow(Homebrew::Install).to receive(:check_cc_argv)
  end

  def stub_formula_install(cmd, formula, formula_installer, cask = nil)
    allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil)
    allow(Homebrew::Trust).to receive(:trust_fully_qualified_items!)
    allow(cmd.args.named).to receive(:to_formulae_and_casks)
      .with(method: :bottle, warn: false)
      .and_return([formula, cask].compact)
    allow(Homebrew::Install).to receive_messages(
      perform_preinstall_checks_once: nil,
      check_cc_argv:                  nil,
      install_formula?:               true,
      formula_installers:             [formula_installer],
    )
  end

  context "with a dependant and --yes" do
    let(:cmd) { described_class.new(["--yes", "testball"]) }

    let(:formula_installer) { FormulaInstaller.new(prefetch_formula("testball")) }

    let(:dependants) do
      Homebrew::Upgrade::Dependents.new(upgradeable: [dependant_installer.formula], pinned: [],
                                        skipped: [])
    end

    let(:install_request) do
      receive(:install_formulae).with([formula_installer], dry_run: false, verbose: false, cleanup: false,
                                                           planned_version_changes: [])
                                .ordered
                                .and_return([formula_installer.formula])
    end

    before { stub_formula_install(cmd, formula_installer.formula, formula_installer) }

    it "starts formula prelude fetches before dependant checks", :aggregate_failures do
      expect_dependant_prefetch(formula_installer, dependant_installer, dependants)
      expect(Homebrew::Install).to install_request
      expect_dependant_upgrade(dependants, dependant_installer, formula_installer.formula, dry_run: false)
      cmd.run
    end
  end

  context "with a dependant and --dry-run" do
    let(:cmd) { described_class.new(["--dry-run", "testball"]) }

    let(:formula_installer) { FormulaInstaller.new(prefetch_formula("testball")) }

    before do
      dependants = Homebrew::Upgrade::Dependents.new(upgradeable: [dependant_installer.formula], pinned: [],
                                                     skipped: [])
      stub_formula_install(cmd, formula_installer.formula, formula_installer)
      allow(Homebrew::Upgrade).to receive(:dependants).and_return(dependants)
      allow(formula_installer).to receive(:compute_dependencies).and_return([])
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
    end

    it "aligns the dependents with the plan" do
      expect { cmd.run }.to output(<<~EOS).to_stdout
        ==> Would install 1 formula:
        testball   0.1  (from source)
        ==> Would upgrade 1 dependent of upgraded formula:
        dependant  0.1
      EOS
    end
  end

  context "with a partial download failure" do
    let!(:command) { described_class.new(["--yes", "testball"]) }

    let(:test_formula) { prefetch_formula("testball") }

    let(:formula_installer) do
      instance_double(FormulaInstaller, formula: test_formula, download_queue: nil, prelude_fetch: nil)
    end

    before do
      download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])

      stub_formula_install(command, test_formula, formula_installer)
      allow(Homebrew::Install).to receive(:enqueue_formulae).and_return([formula_installer])
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      allow(formula_installer).to receive(:download_queue=)
      stub_no_dependants
      stub_install_cleanup
      # A failure earlier in the run (e.g. one download of many) must not stop
      # the packages that are ready from being installed.
      Homebrew.failed = true
    end

    it "installs what did download" do
      expect(Homebrew::Install).to receive(:install_formulae)
        .with([formula_installer], dry_run: false, verbose: false, cleanup: false, planned_version_changes: [])
        .and_return([test_formula])

      command.run
    end
  end

  context "when a cask installation fails" do
    let!(:cmd) { described_class.new(["--yes", "local-caffeine"]) }

    it "names the failed cask", :cask do
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = instance_double(Cask::Installer, cask:)
      allow(installer).to receive(:install).and_raise("uh-oh")

      expect { cmd.install_casks([cask], [], [], [installer], [], installed_on_request: true) }
        .to output(/local-caffeine: uh-oh/).to_stderr
    end
  end

  def stub_cask_prefetch
    cmd = described_class.new(["--yes", "--cask", "local-caffeine"])
    queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    stub_cask_install(cmd, cask, queue)
    stub_no_dependants
    stub_install_cleanup
    [cmd, cask]
  end

  context "with a failed cask prefetch" do
    let!(:command) do
      cmd, cask = stub_cask_prefetch
      installer = instance_double(Cask::Installer, cask:, enqueue_downloads: nil, download_failed!: nil)
      error = Cask::CaskError.new("local-caffeine: This cask does not run on macOS versions older than Tahoe.")

      allow(Cask::Installer).to receive(:new).and_return(installer)
      allow(installer).to receive(:enqueue_downloads).and_raise(error)
      cmd
    end

    it "reports the failure only once", :cask do
      expect { command.run }.to output(<<~EOS).to_stderr
        Error: local-caffeine: This cask does not run on macOS versions older than Tahoe.
      EOS
    end
  end

  context "with another error before installing it" do
    let(:calls) { [] }

    before do
      cmd, cask = stub_cask_prefetch
      prefetch_installer = instance_double(Cask::Installer, cask:, download_failed!: nil)
      installer = instance_double(Cask::Installer, cask:)

      allow(Cask::Installer).to receive(:new).and_return(prefetch_installer, installer)
      allow(prefetch_installer).to receive(:enqueue_downloads).and_raise(URI::InvalidURIError, "bad URI")
      allow(Homebrew::Install).to receive(:ofail)
      allow(installer).to receive(:download_with_checks) { calls << :download }
      allow(Utils::Analytics).to receive(:report_installs)
      allow(Utils::Analytics).to receive(:report_installs).with(casks: [installer]) { calls << :report }
      allow(installer).to receive(:install) { calls << :install }
      allow(Homebrew::Cleanup).to receive(:install_clean!)

      cmd.run
    end

    it "downloads and reports a cask whose prefetch failed", :cask do
      expect(calls).to eq([:download, :report, :install])
    end
  end

  def expect_downloads(queue, packages)
    ["Fetching downloads for: #{packages}", "Fetching dependency downloads"].each do |heading|
      expect(queue).to receive(:fetch).with(heading:).ordered
    end
  end

  context "with a cask install" do
    subject(:cmd) { described_class.new(["--yes", "local-caffeine"]) }

    let(:download_queue) do
      instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    end

    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:installer) do
      instance_double(Cask::Installer, cask:, install: nil, enqueue_downloads: nil,
                                                    enqueue_dependency_downloads: nil)
    end

    before do
      stub_cask_install(cmd, cask, download_queue)
      allow(Homebrew::Upgrade).to receive_messages(
        dependants:                   Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []),
        dependent_formula_installers: [],
        upgrade_dependents:           [],
      )
      allow(Cask::Installer).to receive(:new).and_return(installer)
    end

    it "cleans the cask before displaying deferred caveats", :aggregate_failures, :cask do
      expect_downloads(download_queue, "local-caffeine")
      expect(installer).to receive(:install).ordered
      cleanup_steps = [
        [Homebrew::Cleanup, :install_clean!, { formulae: [], casks: [cask] }],
        [Homebrew::Cleanup, :periodic_clean!, { dry_run: false }],
        [Homebrew.messages, :display_messages, { force_caveats: true, display_times: false }],
      ]
      cleanup_steps.each { |target, action, options| expect(target).to receive(action).with(**options).ordered }
      cmd.run
    end
  end

  context "with metadata-only prelude fetches when asking" do
    let(:cmd) { described_class.new(["testball"]) }

    let(:download_queue) do
      downloads = { instance_double(Downloadable) => nil }
      instance_double(Homebrew::DownloadQueue, shutdown: nil, failed_downloads: [], downloads:)
    end

    let(:formula_installer) do
      formula = prefetch_formula("testball")
      instance_double(FormulaInstaller, formula:)
    end

    let(:dependants) { Homebrew::Upgrade::Dependents.new(upgradeable: [], pinned: [], skipped: []) }

    before do
      stub_formula_install(cmd, formula_installer.formula, formula_installer)
      allow(Homebrew::Install).to receive(:install_formulae).and_return([])
      allow(Homebrew::Upgrade).to receive(:upgrade_dependents).and_return([])
      stub_install_cleanup
    end

    it "drains downloads before the dry-run plan", :aggregate_failures do
      expect_prelude_fetch(formula_installer, download_queue, dependants, metadata_only: true)
      expect(download_queue).to receive(:fetch).ordered
      expect(Homebrew::Install).to receive(:ask_formulae).ordered
      expect_formula_downloads(download_queue, [formula_installer])

      cmd.run
    end
  end

  context "when a cask remains unavailable" do
    let!(:cmd) { described_class.new(["foo"]) }

    let!(:cask_tap) { CoreCaskTap.instance }

    before do
      require "search"

      allow(Tap).to receive_messages(with_formula_name: nil, with_cask_token: nil, untapped_official_taps: [])
      allow(cmd.args.named).to receive(:to_formulae_and_casks).with(method: :bottle, warn: false)
                                                              .and_raise(FormulaOrCaskUnavailableError.new("foo"))
      allow(cask_tap).to receive(:installed?).and_return(false)
      allow(Homebrew::Search).to receive(:search_names).and_return([[], []])
    end

    it "does not install `homebrew/cask`", :aggregate_failures do
      expect(cask_tap).not_to receive(:ensure_installed!)

      expect { cmd.run }.to raise_error(SystemExit)

      expect(Homebrew).to have_failed
    end
  end

  context "when installing Formulae" do
    subject(:install_output) { /#{Regexp.escape(source_formula_prefix)}.*#{Regexp.escape(bottle_formula_prefix)}/m }

    before do
      setup_test_formula "sourceball", <<~RUBY
        url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
        sha256 "#{TESTBALL_SHA256}"

        def install
          (prefix/"built-from-source").write("test")
        end
      RUBY
      setup_test_formula "testball_bottle", 'keg_only "test reason"'
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
    end

    def source_formula_prefix = HOMEBREW_CELLAR/"sourceball/0.1"

    def bottle_formula_prefix = HOMEBREW_CELLAR/"testball_bottle/0.1"

    let(:appdir) { mktmpdir }

    let(:env) { { "HOMEBREW_NO_INSTALL_FROM_API" => "1", "HOMEBREW_TEST_GENERIC_OS" => "1" } }

    let(:args) { ["--appdir=#{appdir}", "sourceball"] }

    def expect_install(*packages, stdout:, stderr: nil)
      result = output(stdout).to_stdout.and be_a_success
      result = result.and output(stderr).to_stderr if stderr
      expect { brew "install", *packages, "local-caffeine", env.dup }.to result
    end

    it "installs Formulae and a Cask as dependencies", :aggregate_failures, :cask, :integration_test do
      expect_install("--dry-run", "--no-ask", *args, stdout: /Would install 1 cask:.*Would install 1 formula:/m)
      expect_install("--yes", "--as-dependency", *args, "testball_bottle", stdout: install_output, stderr: /✔︎.*/m)
      expect([
        source_formula_prefix/"built-from-source",
        bottle_formula_prefix/"bin/helloworld",
        appdir/"Caffeine.app",
      ]).to match([be_a_file, be_a_file, be_a_directory])
      expect([bottle_formula_prefix/"foo/test", HOMEBREW_PREFIX/"bin/helloworld"]).to all(satisfy { |p| !p.file? })
      expect([
        Tab.for_keg(source_formula_prefix).installed_on_request,
        Tab.for_keg(bottle_formula_prefix).installed_on_request,
        Cask::CaskLoader.load("local-caffeine").tab.installed_on_request,
      ]).to eq([false, false, false])
    end
  end

  context "when installing HEAD" do
    let(:formula_name) { "testball1" }

    before do
      repo_path = HOMEBREW_CACHE/"repo"
      (repo_path/"bin").mkpath

      repo_path.cd do
        system "git", "-c", "init.defaultBranch=master", "init"
        system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-foo"
        FileUtils.touch %w[bin/something.bin README]
        system "git", "add", "--all"
        system "git", "commit", "-m", "Initial repo commit"
      end

      setup_test_formula formula_name, <<~RUBY
        version "1.0"

        head "file://#{repo_path}", using: :git

        def install
          prefix.install Dir["*"]
        end
      RUBY

      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
    end

    it "installs a HEAD Formula", :aggregate_failures, :integration_test do
      testball1_prefix = HOMEBREW_CELLAR/"testball1/HEAD-d5eb689"
      env = {
        "HOMEBREW_DOWNLOAD_CONCURRENCY" => "1",
        "HOMEBREW_NO_INSTALL_FROM_API"  => "1",
        "HOMEBREW_TEST_GENERIC_OS"      => "1",
      }
      expect { brew "install", "-y", formula_name, "--HEAD", env }
        .to output(/#{Regexp.escape(testball1_prefix.to_s)}/o).to_stdout
        .and output(/Cloning into/).to_stderr
        .and be_a_success
      expect(testball1_prefix/"foo/test").not_to be_a_file
      expect(testball1_prefix/"bin/something.bin").to be_a_file
    end
  end

  context "with cask upgrades", :cask do
    let(:cmd) { described_class.new(["--yes", "codex"]) }
    let(:download_queue) { instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: []) }

    before do
      formula = prefetch_formula("testball_bottle")
      formula_installer = instance_double(FormulaInstaller, formula:)
      cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      installer = instance_double(Cask::Installer, cask:, enqueue_downloads: nil,
                                                    enqueue_dependency_downloads: nil)

      stub_formula_install(cmd, formula, formula_installer, cask)
      allow(cask).to receive_messages(
        installed?:        true,
        full_name:         "codex",
        installed_version: "0.117.0",
        version:           "0.118.0",
      )
      allow(Cask::Upgrade).to receive(:outdated_casks).and_return([cask])
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      allow(Homebrew::Install).to receive_messages(enqueue_formulae: [formula_installer], install_formulae: [])
      allow(formula_installer).to receive(:download_queue=)
      allow(formula_installer).to receive(:prelude_fetch)
      allow(Cask::Installer).to receive(:new).and_return(installer)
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
    end

    test_each_hash({
      0 => "",
      1 => "",
      2 => <<~EOS,
        ==> Upgraded 1 outdated package:
        codex 0.117.0 -> 0.118.0
      EOS
    }) do |package_count, expected_summary|
      context "with #{package_count} completed operations" do
        before do
          allow(Cask::Upgrade).to receive(:upgrade_casks!)
            .with(any_args, hash_including(skip_prefetch: true, show_upgrade_summary: false)) do |*_, **kwargs|
            package_count.times { |index| Homebrew.messages.package_installed("package-#{index}", 0.0) }
            kwargs[:summary_upgrades]&.push(version_change("codex", "0.117.0", "0.118.0")) if package_count.positive?
            true
          end
        end

        it "prints the expected install upgrade summary" do
          expect_downloads(download_queue, "testball_bottle and codex")
          expect { cmd.run }.to output(expected_summary).to_stdout
        end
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

    it "skips a named cask that an earlier named cask installed as its dependency", :aggregate_failures do
      expect do
        described_class.new(["--yes", "--cask", "with-depends-on-cask", "local-transmission-zip"]).run
      end.to output(/Not upgrading local-transmission-zip, the latest version is already installed/).to_stderr

      expect(Homebrew).not_to have_failed
      expect(Cask::CaskLoader.load("local-transmission-zip")).to be_installed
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

  test_each([
    [false, false, false, true],
    [true, false, false, false],
    [true, true, false, true],
    [false, false, true, false],
  ]) do |as_dependency, on_request, dry_run, expected|
    context "with as_dependency=#{as_dependency}, on_request=#{on_request} and dry_run=#{dry_run}" do
      let(:installed_formula) { prefetch_formula("testball") }

      before do
        installed_formula.prefix.mkpath
        Keg.new(installed_formula.prefix).optlink
        tab = Tab.create(installed_formula)
        tab.installed_on_request = on_request
        tab.write
        cmd = described_class.new(
          ["--quiet", ("--as-dependency" if as_dependency), ("--dry-run" if dry_run), "testball"].compact,
        )
        allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([installed_formula])

        cmd.run

        Tab.clear_cache
      end

      it "handles an installed formula with as_dependency: #{as_dependency}, on_request: #{on_request} " \
         "and dry_run: #{dry_run}" do
        expect(Tab.for_keg(installed_formula.prefix).installed_on_request).to eq(expected)
      end
    end
  end

  it "does not plan any cask downloads for a dry run", :cask do
    cmd = described_class.new(["--dry-run", "--cask", "basic-cask"])
    allow(Homebrew::Install).to receive(:print_dry_run_casks)
    expect(cmd.plan_cask_installation([Cask::CaskLoader.load("basic-cask")])).to eq([[], [], [], []])
  end
end
