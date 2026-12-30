# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/test-bot"

RSpec.describe Homebrew::Cmd::TestBotCmd do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "test-bot"

  it "prints the padded prefix for the current bottle tag" do
    tag = Utils::Bottles::Tag.from_symbol(:arm64_tahoe)
    allow(Utils::Bottles).to receive(:tag).and_return(tag)

    expect { described_class.new(["--print-padded-prefix"]).run }
      .to output("#{tag.padded_prefix}\n").to_stdout
  end

  it "fails when the current bottle tag has no padded prefix" do
    tag = Utils::Bottles::Tag.from_symbol(:tahoe)
    allow(Utils::Bottles).to receive(:tag).and_return(tag)

    expect { described_class.new(["--print-padded-prefix"]).run }
      .to raise_error(SystemExit)
      .and output(/No padded bottle prefix is available for #{tag}/).to_stderr
  end

  describe "#run" do
    before do
      %w[GITHUB_ACTIONS HOMEBREW_COLOR HOMEBREW_GITHUB_ACTIONS HOMEBREW_TEST_BOT].each { |name| ENV.delete(name) }
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Homebrew::TestBot).to receive(:run!)
    end

    it "runs the test bot with its arguments" do
      command = described_class.new([])
      expect(Homebrew::TestBot).to receive(:run!).with(command.args)

      command.run
    end

    it "marks the environment as a test-bot run before running the test bot" do
      test_bot_environment = T.let(nil, T.nilable(String))
      allow(Homebrew::TestBot).to receive(:run!) { test_bot_environment = ENV.fetch("HOMEBREW_TEST_BOT", nil) }
      described_class.new([]).run

      expect(test_bot_environment).to eq("1")
    end

    it "does not change the output settings outside GitHub Actions" do
      described_class.new([]).run

      expect(ENV.to_h.slice("HOMEBREW_COLOR", "HOMEBREW_GITHUB_ACTIONS")).to be_empty
    end

    it "enables colour and GitHub Actions output in GitHub Actions" do
      ENV["GITHUB_ACTIONS"] = "true"
      described_class.new([]).run

      expect(ENV.to_h.slice("HOMEBREW_COLOR", "HOMEBREW_GITHUB_ACTIONS"))
        .to eq("HOMEBREW_COLOR" => "1", "HOMEBREW_GITHUB_ACTIONS" => "1")
    end

    test_each [[[], "for a full run"], [["--only-formulae"], "when passed --only-formulae"]] do |options, condition|
      it "installs the ast gems #{condition}" do
        expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["ast"])

        described_class.new(options).run
      end
    end

    it "does not install any gems when only cleaning up" do
      expect(Utils::GemSetup).not_to receive(:install_bundler_gems!)

      described_class.new(["--only-cleanup-before"]).run
    end
  end

  context "when testing casks", :cask do
    before { ENV.delete("GITHUB_ACTIONS") }

    around do |example|
      Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
    end

    sig { params(selection: T::Array[String]).void }
    def run_cask_lifecycle(selection)
      args = described_class.new(%w[--dry-run --junit --added-casks=local-caffeine] + selection).args
      Homebrew::TestBot::TestRunner.run!(CoreCaskTap.instance, git: "git", args:)
    end

    test_each([%w[--skip-setup homebrew/cask/local-caffeine], %w[--skip-setup --testing-casks=local-caffeine],
               %w[--only-casks local-caffeine]]) do |selection|
      it "runs the cask lifecycle for #{selection.join(" ")} without running the bottle stages" do
        expect { run_cask_lifecycle(selection) }
          .to output(/local-caffeine --online --new.*uninstall --cask local-caffeine\nAll steps passed\./m)
          .to_stdout
      end

      it "reports the dry-run installation time for #{selection.join(" ")}" do
        run_cask_lifecycle(selection)
        report = REXML::Document.new(File.read("brew-test-bot.xml"))
        expect(REXML::XPath.first(report, "//testcase[@name='install --cask local-caffeine']/@time").to_s)
          .to eq("0.0")
      end
    end

    sig { params(switches: T::Array[String]).void }
    def run_selected_casks(switches)
      args = described_class.new(%w[--only-casks --dry-run --testing-casks=local-caffeine,local-transmission-zip
                                    --added-casks=local-caffeine --skip-install] + switches).args
      Homebrew::TestBot::TestRunner.run!(nil, git: "git", args:)
    end

    test_each([
      [[], "--online --new"],
      [%w[--skip-new], "--online --strict"],
      [%w[--skip-new --skip-new-strict], "--online"],
      [%w[--skip-online-checks], "--strict"],
    ]) do |switches, expected|
      it "skips package detection for #{expected}" do
        expect(Homebrew::TestBot::PackagesDetect).not_to receive(:new)
        run_selected_casks(switches)
      end

      it "audits the selected new cask with #{expected} without detecting packages again" do
        changed = "audit --cask local-transmission-zip"
        changed += " --online" unless switches.include?("--skip-online-checks")
        expect { run_selected_casks(switches) }.to output(/local-caffeine #{expected}\n.*#{changed}\n/m).to_stdout
      end
    end
  end
end
