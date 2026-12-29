# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/generate-cask-ci-matrix"
require "test_bot/packages_detect"

RSpec.describe Homebrew::DevCmd::GenerateCaskCiMatrix do
  it_behaves_like "parseable arguments"

  describe "tap syntax jobs" do
    let(:stdout) { StringIO.new }

    before do
      ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask"
      ENV.delete("GITHUB_OUTPUT")
      command = described_class.new(["--syntax-only"])
      allow(Cask::CI::RunnerMatrix).to receive(:random_runner).and_return({ name: "macos-26" })

      allow(command).to receive(:puts) { |output| stdout.puts(output) }

      command.run
    end

    it "generates current and stable jobs" do
      expect(JSON.parse(stdout.string)).to eq(
        [
          {
            "name"   => "tap_syntax (macos-26)",
            "tap"    => "homebrew/cask",
            "runner" => "macos-26",
            "stable" => false,
          },
          {
            "name"       => "tap_syntax (stable) (macos-26)",
            "tap"        => "homebrew/cask",
            "runner"     => "macos-26",
            "stable"     => true,
            "skip_audit" => true,
          },
        ],
      )
    end
  end

  context "for syntax-only changes" do
    before { ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask" }

    it "outputs an empty runners matrix" do
      path = mktmpdir
      output = path/"output"
      ENV["GITHUB_OUTPUT"] = output.to_s
      described_class.new(["--syntax-only"]).run

      expect(output.readlines(chomp: true)).to include("runners=[]")
    end
  end

  context "when the matrix exceeds GitHub's job limit" do
    let(:command) { described_class.new(["--testing-casks=test"]) }

    before do
      ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask"
      ENV.delete("GITHUB_OUTPUT")
      command
      allow(Cask::CI::RunnerMatrix).to receive(:generate).and_return(Array.new(Cask::CI::RunnerMatrix::MAX_JOBS - 1,
                                                                               {}))
    end

    it "rejects the matrix" do
      expect { command.run }
        .to output("Error: Maximum job matrix size exceeded: 257/256\n").to_stderr
        .and raise_error(SystemExit)
    end
  end

  context "with a clean cask tap" do
    before do
      CoreCaskTap.instance.path.cd do
        system "git", "init", "--quiet"
        system "git", "-c", "user.name=Homebrew Tests", "-c", "user.email=tests@brew.sh",
               "commit", "--quiet", "--allow-empty", "-m", "initial"
        system "git", "branch", "origin"
      end
    end

    let(:brew_env) do
      # Run without the Sorbet runtime so this exercises the same `require` graph as
      # a real `brew generate-cask-ci-matrix`, which loads fewer files.
      {
        "CI"                        => "1",
        "GITHUB_OUTPUT"             => (Pathname.pwd/"output").to_s,
        "GITHUB_REPOSITORY"         => "Homebrew/homebrew-cask",
        "HOMEBREW_SORBET_RECURSIVE" => nil,
        "HOMEBREW_SORBET_RUNTIME"   => nil,
      }
    end

    let(:runners) { File.readlines("output").grep(/^runners=/).fetch(0).delete_prefix("runners=") }

    it "generates a cask matrix in a clean process", :aggregate_failures, :cask, :integration_test, :no_api do
      CoreCaskTap.instance.path.cd do
        expect { brew "generate-cask-ci-matrix", "--cask", "local-caffeine", brew_env }
          .to be_a_success.and output(/"token": "local-caffeine"/).to_stdout
        expect(JSON.parse(runners).map { |job| job.fetch("cask").fetch("token") }.uniq).to eq(["local-caffeine"])
      end
    end
  end

  context "when choosing the casks to test" do
    before do
      ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask"
      ENV.delete("GITHUB_OUTPUT")
    end

    it "requires `--testing-casks`, `--cask` or `--url`" do
      expect { described_class.new([]).run }
        .to raise_error(UsageError, /Specify `--testing-casks`, `--cask` or `--url`\./)
    end

    it "requires a named argument with `--cask`" do
      expect { described_class.new(["--cask"]).run }
        .to raise_error(UsageError, /Please provide a `--cask` or `--url` argument\./)
    end

    it "tests the casks added and modified by the pull request given with `--url`" do
      url = "https://api.github.com/repos/Homebrew/homebrew-cask/pulls/1"
      tap = Tap.fetch("Homebrew/homebrew-cask")
      allow(GitHub::API).to receive(:open_rest).with(url).and_return("labels" => [])
      allow(Homebrew::TestBot::PackagesDetect).to receive(:changed_packages)
        .with(tap, "origin...HEAD", check_cask_paths: true)
        .and_return({ formula: [[], [], []], cask: [["added"], ["modified"], ["deleted"]] })
      expect(Cask::CI::RunnerMatrix).to receive(:generate)
        .with(tap, ["added", "modified"], added_casks: ["added"], labels: [], skip_install: false, new_cask: false)
        .and_return([])

      described_class.new(["--url", url]).run
    end
  end

  context "without diffing the checkout" do
    before do
      ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask"
      ENV.delete("GITHUB_OUTPUT")
    end

    it "uses detected casks and their additions", :cask, :no_api do
      stdout = StringIO.new
      command = described_class.new(["--testing-casks=local-caffeine", "--added-casks=local-caffeine"])
      allow(command).to receive(:puts) { |output| stdout.puts(output) }

      command.run

      expect(JSON.parse(stdout.string).filter_map { |row| row["audit_args"] }.uniq).to eq([%w[--online --new]])
    end
  end
end
