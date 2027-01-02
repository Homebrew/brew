# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/check"
require "bundle/dsl"
require "bundle/skipper"

RSpec.describe Homebrew::Cmd::Bundle::CheckSubcommand, :no_api do
  let(:do_check) do
    described_class.new(args_for_subcommand(:check), context:).run
  end
  let(:context) { bundle_subcommand_context(:check, no_upgrade:, verbose:) }
  let(:no_upgrade) { false }
  let(:verbose) { false }

  before do
    Homebrew::Bundle::Checker.reset!
    allow_any_instance_of(IO).to receive(:puts)
    allow(Homebrew::Bundle::MacAppStore).to receive(:app_ids).and_return([])
  end

  context "when dependencies are satisfied" do
    it "does not raise an error" do
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      nothing = []
      allow(Homebrew::Bundle::Checker).to receive_messages(casks_to_install:    nothing,
                                                           formulae_to_install: nothing,
                                                           apps_to_install:     nothing,
                                                           taps_to_tap:         nothing)
      expect { do_check }.not_to raise_error
    end

    context "with both casks and formulae installed" do
      let(:brewfile) { mktmpdir/"Brewfile" }

      before do
        allow(Formulary).to receive(:loader_for).and_call_original
        setup_test_formula "testball", tab_attributes: { installed_on_request: true }

        installed_caskfile = Cask::Caskroom.path/
                             "local-caffeine/.metadata/1.2.3/20250101000000.000/Casks/local-caffeine.rb"
        installed_caskfile.dirname.mkpath
        FileUtils.cp cask_path("local-caffeine"), installed_caskfile

        brewfile.write <<~RUBY
          brew "testball", link: false
          cask "local-caffeine"
        RUBY
      end

      it "recognises the installed casks", :cask, :integration_test do
        brew_env = {
          "HOMEBREW_SORBET_RECURSIVE" => nil,
          "HOMEBREW_SORBET_RUNTIME"   => nil,
        }

        expect { brew "bundle", "check", "--no-upgrade", "--verbose", "--file=#{brewfile}", brew_env }
          .to output("The Brewfile's dependencies are satisfied.\n").to_stdout
          .and not_to_output.to_stderr.and be_a_success
      end
    end
  end

  context "when no dependencies are specified" do
    it "does not raise an error" do
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow_any_instance_of(Homebrew::Bundle::Dsl).to receive(:entries).and_return([])
      expect { do_check }.not_to raise_error
    end
  end

  context "when casks are not installed", :needs_macos do
    it "raises an error" do
      allow(Homebrew::Bundle).to receive(:cask_installed?).and_return(true)
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
      allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
      allow_any_instance_of(Pathname).to receive(:read).and_return("cask 'abc'")
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when formulae are not installed" do
    let(:verbose) { true }

    describe "failure reporting" do
      before do
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
        allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
        allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
      end

      it "raises an error and outputs to stderr" do
        expect { do_check }.to raise_error(SystemExit).and \
          output(/Some Brewfile entries are not satisfied/).to_stderr.and \
            not_to_output(/Some Brewfile entries are not satisfied/).to_stdout
      end

      it "keeps the selected file in the install guidance" do
        context = bundle_subcommand_context(:check, no_upgrade:, verbose:, file: "/tmp/Project Brewfile")
        command = described_class.new(args_for_subcommand(:check), context:)
        expect { command.run }.to raise_error(SystemExit).and \
          output(%r{brew bundle install --file=/tmp/Project\\ Brewfile}).to_stderr
      end

      it "keeps the global selection in the install guidance" do
        context = bundle_subcommand_context(:check, no_upgrade:, verbose:, global: true)
        command = described_class.new(args_for_subcommand(:check), context:)
        expect { command.run }.to raise_error(SystemExit).and output(/brew bundle install --global/).to_stderr
      end
    end

    context "when HOMEBREW_BUNDLE_CHECK_ALREADY_OUTPUT_FORMULAE_ERRORS is set" do
      before do
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
        allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
        allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
        ENV["HOMEBREW_BUNDLE_CHECK_ALREADY_OUTPUT_FORMULAE_ERRORS"] = "abc"
      end

      it "prints the install hint without repeating the formula errors" do
        expect { do_check }.to raise_error(SystemExit).and \
          output("Run `brew bundle install` to install missing dependencies.\n").to_stderr
      end
    end

    it "does not raise error on skippable formula" do
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
      allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
      allow(Homebrew::Bundle::Skipper).to receive(:skip?).and_return(true)
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
      expect { do_check }.not_to raise_error
    end
  end

  context "when formulae have the wrong link status" do
    before do
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
      allow(Homebrew::Bundle::Brew).to receive_messages(upgradable_formulae: [], installed_formulae: ["abc"])
      stub_formula_loader formula("abc") {
        T.bind(self, T.class_of(Formula))
        url "abc-1.0"
      }
    end

    it "raises an error" do
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc', link: true")
      allow(Formula["abc"]).to receive_messages(linked?: false, keg_only?: false)

      expect { do_check }.to raise_error(SystemExit).and \
        output(/Run `brew bundle check --verbose` to list them\./).to_stderr
    end

    it "raises an error for an implicitly unlinked non-keg-only formula" do
      Homebrew::Bundle::Brew.formulae_by_name = { "abc" => { link?: false } }
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
      allow(Formula["abc"]).to receive(:linked?).and_return(false)

      expect { do_check }.to raise_error(SystemExit).and \
        output(/Run `brew bundle check --verbose` to list them\./).to_stderr
    end

    it "does not raise an error when live link status satisfies an implicit check" do
      Homebrew::Bundle::Brew.formulae_by_name = { "abc" => { link?: false } }
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
      allow(Formula["abc"]).to receive(:linked?).and_return(true)

      expect { do_check }.not_to raise_error
    end

    context "with verbose mode enabled" do
      let(:verbose) { true }

      it "outputs the link status error" do
        allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc', link: false")
        allow(Formula["abc"]).to receive_messages(linked?: true, keg_only?: false)

        expect { do_check }.to raise_error(SystemExit).and \
          output(/Formula abc needs to be unlinked\./).to_stderr
      end

      it "outputs the implicit link status error" do
        Homebrew::Bundle::Brew.formulae_by_name = { "abc" => { link?: true } }
        allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
        allow(Formula["abc"]).to receive(:linked?).and_return(true)

        expect { do_check }.to raise_error(SystemExit).and \
          output(/Formula abc needs to be unlinked\./).to_stderr
      end
    end

    context "with install mode enabled" do
      let!(:args) do
        args_for_subcommand(:check, install?: true, global?: false, verbose?: false, upgrade_formulae: nil,
                                           file: nil)
      end

      before do
        allow(Utils::Output).to receive(:redirect_stdout).and_yield
        allow(Homebrew::Bundle::Brew).to receive(:install!).and_return(true)
        allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc', link: true")
        allow(Formula["abc"]).to receive_messages(linked?: false, keg_only?: false)
      end

      it "raises an error after install leaves a formula with the wrong link status" do
        expect { Homebrew::Cmd::Bundle.dispatch(args, extensions: Homebrew::Bundle.extensions) }
          .to raise_error(SystemExit).and \
            output(/Run `brew bundle check --verbose` to list them\./).to_stderr
      end
    end
  end

  context "when taps are not tapped" do
    it "raises an error" do
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
      allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
      allow_any_instance_of(Pathname).to receive(:read).and_return("tap 'abc/def'")
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when apps are not installed", :needs_macos do
    it "raises an error" do
      allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
      allow_any_instance_of(Pathname).to receive(:read).and_return("mas 'foo', id: 123")
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when service is not started and app not installed" do
    let(:verbose) { true }
    let(:expected_output) do
      <<~MSG
        Some Brewfile entries are not satisfied.
        → App foo needs to be installed or updated.
        → Service def needs to be started.
        Run `brew bundle install` to install missing dependencies.
      MSG
    end

    before do
      Homebrew::Bundle::Checker.reset!
      allow_any_instance_of(Homebrew::Bundle::MacAppStore).to \
        receive(:installed_and_up_to_date?).and_return(false)
      allow(Homebrew::Bundle::Brew).to receive_messages(installed_formulae:  ["abc", "def"],
                                                        upgradable_formulae: [])
      allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with("abc").and_return(true)
      allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with("def").and_return(false)
    end

    it "does not raise error when no service needs to be started", :aggregate_failures do
      Homebrew::Bundle::Checker.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")

      expect(Homebrew::Bundle::Brew.installed_formulae).to include("abc")
      expect(Homebrew::Bundle::Cask.installed_casks).not_to include("abc")
      expect(Homebrew::Bundle::Brew::Services.started?("abc")).to be(true)

      expect { do_check }.not_to raise_error
    end

    context "when restart_service is true" do
      it "raises an error" do
        allow_any_instance_of(Pathname)
          .to receive(:read).and_return("brew 'abc', restart_service: true\nbrew 'def', restart_service: true")
        allow_any_instance_of(Homebrew::Bundle::MacAppStore)
          .to receive(:format_checkable).and_return(1 => "foo")
        expect { do_check }.to raise_error(SystemExit).and output(expected_output).to_stderr
      end
    end

    context "when start_service is true" do
      it "raises an error" do
        allow_any_instance_of(Pathname)
          .to receive(:read).and_return("brew 'abc', start_service: true\nbrew 'def', start_service: true")
        allow_any_instance_of(Homebrew::Bundle::MacAppStore)
          .to receive(:format_checkable).and_return(1 => "foo")
        expect { do_check }.to raise_error(SystemExit).and output(expected_output).to_stderr
      end
    end
  end

  context "when app not installed and `no_upgrade` is true" do
    let(:expected_output) do
      <<~MSG
        Some Brewfile entries are not satisfied.
        → App foo needs to be installed.
        Run `brew bundle install` to install missing dependencies.
      MSG
    end
    let(:no_upgrade) { true }
    let(:verbose) { true }

    before do
      Homebrew::Bundle::Checker.reset!
      allow_any_instance_of(Homebrew::Bundle::MacAppStore).to \
        receive(:installed_and_up_to_date?).and_return(false)
      allow(Homebrew::Bundle::Brew).to receive(:installed_formulae).and_return(["abc", "def"])
    end

    it "raises an error that doesn't mention upgrade" do
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'")
      allow_any_instance_of(Homebrew::Bundle::MacAppStore).to \
        receive(:format_checkable).and_return(1 => "foo")
      expect { do_check }.to raise_error(SystemExit).and output(expected_output).to_stderr
    end
  end

  context "when extension not installed" do
    let(:expected_output) do
      <<~MSG
        Some Brewfile entries are not satisfied.
        → VSCode Extension foo needs to be installed.
        Run `brew bundle install` to install missing dependencies.
      MSG
    end
    let(:verbose) { true }

    before do
      Homebrew::Bundle::Checker.reset!
      allow_any_instance_of(Homebrew::Bundle::VscodeExtension).to \
        receive(:installed_and_up_to_date?).and_return(false)
    end

    it "raises an error that doesn't mention upgrade" do
      allow_any_instance_of(Pathname).to receive(:read).and_return("vscode 'foo'")
      expect { do_check }.to raise_error(SystemExit).and output(expected_output).to_stderr
    end
  end

  context "when there are taps to install" do
    before do
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(Homebrew::Bundle::Checker).to receive(:taps_to_tap).and_return(["asdf"])
    end

    it "does not check for casks", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:casks_to_install)
      expect { do_check }.to raise_error(SystemExit)
    end

    it "does not check for formulae", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:formulae_to_install)
      expect { do_check }.to raise_error(SystemExit)
    end

    it "does not check for apps", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:apps_to_install)
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when there are VSCode extensions to install" do
    before do
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(Homebrew::Bundle::Checker).to receive(:registered_extensions_to_install).and_return(["asdf"])
    end

    it "does not check for formulae", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:formulae_to_install)
      expect { do_check }.to raise_error(SystemExit)
    end

    it "does not check for apps", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:apps_to_install)
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when there are formulae to install" do
    before do
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(Homebrew::Bundle::Checker).to \
        receive_messages(taps_to_tap:         [],
                         casks_to_install:    [],
                         apps_to_install:     [],
                         formulae_to_install: ["one"])
    end

    it "does not start formulae", :aggregate_failures do
      expect(Homebrew::Bundle::Checker).not_to receive(:formulae_to_start)
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when verbose mode is not enabled" do
    it "stops checking after the first missing formula", :aggregate_failures do
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
      allow(Homebrew::Bundle::Brew).to receive(:upgradable_formulae).and_return([])
      allow_any_instance_of(Pathname).to receive(:read).and_return("brew 'abc'\nbrew 'def'")

      expect_any_instance_of(Homebrew::Bundle::Brew).to \
        receive(:exit_early_check).once.and_call_original
      expect { do_check }.to raise_error(SystemExit)
    end

    it "stops checking after the first missing cask", :aggregate_failures, :needs_macos do
      allow_any_instance_of(Pathname).to receive(:read).and_return("cask 'abc'\ncask 'def'")

      expect_any_instance_of(Homebrew::Bundle::Cask).to \
        receive(:exit_early_check).once.and_call_original
      expect { do_check }.to raise_error(SystemExit)
    end

    it "stops checking after the first missing mac app", :aggregate_failures, :needs_macos do
      allow_any_instance_of(Pathname).to receive(:read).and_return("mas 'foo', id: 123\nmas 'bar', id: 456")

      expect_any_instance_of(Homebrew::Bundle::MacAppStore).to \
        receive(:exit_early_check).once.and_call_original
      expect { do_check }.to raise_error(SystemExit)
    end

    it "stops checking after the first VSCode extension", :aggregate_failures do
      allow_any_instance_of(Pathname).to receive(:read).and_return("vscode 'abc'\nvscode 'def'")
      allow(Homebrew::Bundle::VscodeExtension).to receive(:installed_extensions).and_return([])

      expect_any_instance_of(Homebrew::Bundle::VscodeExtension).to \
        receive(:exit_early_check).once.and_call_original
      expect { do_check }.to raise_error(SystemExit)
    end
  end

  context "when a new checker fails to implement installed_and_up_to_date" do
    it "raises an exception" do
      stub_const("TestChecker", Class.new(Homebrew::Bundle::PackageType) do
        def self.type = :test
        def self.check_label = "Test"

        def self.reset!; end

        def self.preinstall!(*, **); end
        def self.install!(*, **); end
        def self.dump = ""
      end.freeze)

      test_entry = Homebrew::Bundle::Dsl::Entry.new(:test, "test")
      expect { TestChecker.new.find_actionable([test_entry]) }.to raise_error(NotImplementedError)
    end
  end
end
