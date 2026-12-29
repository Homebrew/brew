# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/edit"

RSpec.describe Homebrew::DevCmd::Edit do
  it_behaves_like "parseable arguments"

  context "with a formula and a cask path" do
    before do
      HOMEBREW_REPOSITORY.cd { system "git", "init" }

      setup_test_formula "testball"
    end

    it "opens the formula and prints the cask's path", :aggregate_failures, :cask, :integration_test do
      expect { brew "edit", "testball", "HOMEBREW_EDITOR" => "/bin/cat", "HOMEBREW_NO_ENV_HINTS" => "1" }
        .to output(/# something here/).to_stdout.and not_to_output.to_stderr.and be_a_success
      expect { brew "edit", "--print-path", "--cask", "local-caffeine" }
        .to output("#{CoreCaskTap.instance.cask_dir}/local-caffeine.rb\n").to_stdout
        .and not_to_output.to_stderr.and be_a_success
    end
  end

  it "names the missing canonical tap in a linked worktree" do
    (HOMEBREW_REPOSITORY/".git").write("gitdir: #{mktmpdir}\n")

    allow(CoreTap.instance).to receive(:installed?).and_return(true)
    allow(CoreCaskTap.instance).to receive(:installed?).and_return(true)

    expect { described_class.new(["someuser/sometap"]).run }
      .to raise_error(TapUnavailableError, %r{No available tap someuser/sometap\.})
  end

  context "with an untapped core repository" do
    before do
      (HOMEBREW_REPOSITORY/".git").mkpath

      allow(CoreTap.instance).to receive(:installed?).and_return(false)

      require "api"
      allow(Homebrew::API).to receive(:formula_name?).with("testball").and_return(true)
      allow(Homebrew::API::Formula).to receive(:all_formulae).and_return("testball" => {})
      allow(Utils::Editor).to receive(:open)
      allow(CoreTap.instance).to receive(:install).with(force: true) do
        allow(CoreTap.instance).to receive(:installed?).and_return(true)
        CoreTap.instance.clear_cache

        write_test_file(CoreTap.instance.path/"Formula"/"testball.rb", <<~RUBY)
          class Testball < Formula
            url "https://brew.sh/testball-1.0"
          end
        RUBY
      end
    end

    it "auto-taps core when editing an API-known formula without the tap installed" do
      expect(CoreTap.instance).to receive(:install).with(force: true).once
      described_class.new(["testball"]).run
    end
  end

  it "requires Homebrew's Git repository" do
    expect { described_class.new([]).run }
      .to raise_error(SystemExit).and output(/Homebrew's Git repository has not been set up\./).to_stderr
  end

  context "with Homebrew's Git repository" do
    before do
      (HOMEBREW_REPOSITORY/".git").mkpath

      require "api"
      allow(Homebrew::API).to receive_messages(formula_name?: false, cask_token?: false)
      allow(Utils::Editor).to receive(:open)
    end

    it "opens the repository without named arguments" do
      ENV["HOMEBREW_EDITOR"] = "vim"
      expect(Utils::Editor).to receive(:open).with(HOMEBREW_REPOSITORY)

      described_class.new([]).run
    end

    it "opens the repository's project in Sublime Text" do
      ENV["HOMEBREW_EDITOR"] = "subl"
      expect(Utils::Editor).to receive(:open)
        .with("--project", HOMEBREW_REPOSITORY/".sublime/homebrew.sublime-project")

      described_class.new([]).run
    end

    it "passes the remote development hook on to Visual Studio Code" do
      ENV["HOMEBREW_EDITOR"] = "code"
      ENV["HOMEBREW_VSCODE_IPC_HOOK_CLI"] = "/vscode-ipc.sock"

      described_class.new([]).run

      expect(ENV.fetch("VSCODE_IPC_HOOK_CLI")).to eq("/vscode-ipc.sock")
    end

    it "suggests creating a formula that does not exist" do
      expect { described_class.new(["--formula", "missing-formula"]).run }.to raise_error(UsageError, <<~EOS)
        Invalid usage: missing-formula doesn't exist on disk.
        Run brew create --set-name missing-formula $URL to create a new formula!
      EOS
    end

    it "suggests tapping core for the missing file of an API-known formula" do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      allow(Homebrew::API).to receive(:formula_name?).with("testball").and_return(true)

      expect { described_class.new([(CoreTap.instance.path/"Formula/testball.rb").to_s]).run }
        .to raise_error(UsageError, <<~EOS)
          Invalid usage: testball doesn't exist on disk.
          Run brew tap --force homebrew/core to tap homebrew/core!
        EOS
    end

    it "suggests creating a cask that does not exist" do
      expect { described_class.new(["--cask", "missing-cask"]).run }.to raise_error(UsageError, <<~EOS)
        Invalid usage: missing-cask doesn't exist on disk.
        Run brew create --cask --set-name missing-cask $URL to create a new cask!
      EOS
    end

    context "with an API-known cask and an untapped cask repository" do
      before { allow(Homebrew::API).to receive(:cask_token?).with("example-cask").and_return(true) }

      it "auto-taps the cask repository", :aggregate_failures do
        cask_path = CoreCaskTap.instance.new_cask_path("example-cask")
        allow(CoreCaskTap.instance).to receive(:install).with(force: true) do
          write_test_file(cask_path, <<~RUBY)
            cask "example-cask" do
              version "1.0"
            end
          RUBY
          CoreCaskTap.instance.clear_cache
        end
        expect(Utils::Editor).to receive(:open).with(cask_path)

        expect { described_class.new(["--cask", "example-cask"]).run }
          .to output(/brew install --verbose --debug example-cask/).to_stdout
      end

      it "suggests tapping the cask repository when the cask is still missing" do
        allow(CoreCaskTap.instance).to receive(:install).with(force: true)

        expect { described_class.new(["--cask", "example-cask"]).run }.to raise_error(UsageError, <<~EOS)
          Invalid usage: example-cask doesn't exist on disk.
          Run brew tap --force homebrew/cask to tap homebrew/cask!
        EOS
      end
    end
  end
end
