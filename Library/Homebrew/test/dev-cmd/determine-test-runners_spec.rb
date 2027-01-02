# typed: true
# frozen_string_literal: true

require "cask/ci/runner_matrix"
require "dev-cmd/determine-test-runners"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::DevCmd::DetermineTestRunners do
  def get_runners(file)
    runner_line = File.open(file, &:first).to_s
    json_text = runner_line[/runners=(.*)/, 1].to_s
    runner_hash = JSON.parse(json_text)
    runner_hash.map { |item| item["runner"].delete_suffix(ephemeral_suffix) }
               .sort
  end

  after do
    FileUtils.rm_f github_output
  end

  let(:arm_linux_runner) { OS::LINUX_CI_ARM_RUNNER }
  # We need to make sure we write to a different path for each example.
  let(:github_output) { "#{TEST_TMPDIR}/github_output#{DetermineRunnerTestHelper.new.number}" }
  let(:ephemeral_suffix) { "-12345" }
  let(:runner_env) do
    {
      "HOMEBREW_LINUX_RUNNER"       => linux_runner,
      "HOMEBREW_MACOS_LONG_TIMEOUT" => "false",
      "GITHUB_BASE_REF"             => nil,
      "GITHUB_EVENT_NAME"           => nil,
      "GITHUB_RUN_ID"               => ephemeral_suffix.split("-").second,
    }.freeze
  end
  let(:all_runners) do
    out = []
    MacOSVersion::SYMBOLS.each_value do |v|
      macos_version = MacOSVersion.new(v)
      next if macos_version < GitHubRunnerMatrix::OLDEST_HOMEBREW_CORE_MACOS_RUNNER
      next if macos_version > GitHubRunnerMatrix::NEWEST_HOMEBREW_CORE_MACOS_RUNNER

      out << "#{v}-arm64"
    end

    out << linux_runner
    out << arm_linux_runner

    out
  end

  def linux_runner = "ubuntu-latest"

  it_behaves_like "parseable arguments"

  it "selects runners and new-cask checks for a detected cask", :cask do
    ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-cask"
    ENV["GITHUB_OUTPUT"] = github_output
    described_class.new(%w[--cask local-caffeine local-caffeine]).run

    rows = JSON.parse(File.open(github_output, &:readline).delete_prefix("runners="))
    expect(rows.map { |row| row.values_at("testing_casks", "added_casks", "test_bot_args") }.uniq)
      .to eq([["local-caffeine", "local-caffeine", ["--only-casks", "--added-casks=local-caffeine"]]])
  end

  it "outputs no cask runners for a syntax-only pull request" do
    ENV["GITHUB_OUTPUT"] = github_output
    url = "https://api.github.com/repos/Homebrew/homebrew-cask/pulls/1"
    allow(GitHub::API).to receive(:open_rest).with(url).and_return("labels" => [{ "name" => "ci-syntax-only" }])

    described_class.new(["--cask", "--url=#{url}", "local-caffeine"]).run

    expect(File.readlines(github_output, chomp: true)).to eq(%w[runners=[] runners_present=false])
  end

  context "when not on GitHub Actions" do
    before { %w[GITHUB_ACTIONS GITHUB_OUTPUT GITHUB_REPOSITORY GITHUB_RUN_ID].each { |name| ENV.delete(name) } }

    it "prints the runners without a run ID" do
      expect { described_class.new(["--all-supported"]).run }
        .to output(/"runner": "\d+-arm64-"/).to_stdout
    end

    it "uses the cask tap when it is not run from a tap" do
      allow(Cask::CI::RunnerMatrix).to receive(:generate).with(CoreCaskTap.instance, ["foo"], any_args).and_return([])

      mktmpdir.cd do
        expect { described_class.new(["--cask", "foo"]).run }.to output("==> Runners\n[]\n").to_stdout
      end
    end
  end

  it "requires `GITHUB_OUTPUT` on GitHub Actions" do
    ENV["GITHUB_ACTIONS"] = "true"
    ENV.delete("GITHUB_OUTPUT")
    url = "https://api.github.com/repos/Homebrew/homebrew-cask/pulls/1"
    allow(GitHub::API).to receive(:open_rest).with(url).and_return("labels" => [{ "name" => "ci-syntax-only" }])

    expect { described_class.new(["--cask", "--url=#{url}", "local-caffeine"]).run }
      .to raise_error(KeyError, /GITHUB_OUTPUT/).and output("==> Runners\n[]\n").to_stdout
  end

  it "requires a formula unless `--all-supported` is passed" do
    expect { described_class.new([]).run }
      .to raise_error(Homebrew::CLI::MinNamedArgumentsError, /requires at least 1 named argument/)
  end

  it "rejects formulae together with `--all-supported`" do
    expect { described_class.new(["--all-supported", "testball"]).run }
      .to raise_error(UsageError, /`--all-supported` is mutually exclusive to other arguments\./)
  end

  it "rejects a `--dependent-shards` value that is not a positive integer" do
    stub_formula_loader formula("testball", url: "https://brew.sh/testball-1.0.tgz")

    expect { described_class.new(["--dependents", "--dependent-shards=0", "testball"]).run }
      .to raise_error(UsageError, /`--dependent-shards` must be a positive integer\./)
  end

  context "for a removed bottle block" do
    before do
      path = setup_test_formula "testball", bottle_block: <<~RUBY
        bottle do
          sha256 arm64_golden_gate: "#{"a" * 64}"
        end
      RUBY
      git = ->(*args) { Utils.safe_popen_read("git", "-C", CoreTap.instance.path, *args) }
      git.call("init", "--quiet")
      git.call("add", path)
      git.call("-c", "user.name=Test", "-c", "user.email=test@brew.sh", "commit", "--quiet", "--no-gpg-sign", "-m",
               "Initial bottle")
      revision = git.call("rev-parse", "HEAD").strip
      git.call("update-ref", "refs/remotes/origin/main", revision)
      git.call("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
      setup_test_formula "testball"
    end

    it "keeps base-branch transition coverage", :aggregate_failures, :integration_test do
      expect { brew "determine-test-runners", "testball", runner_env.merge({ "GITHUB_OUTPUT" => github_output }) }
        .to not_to_output.to_stderr.and be_a_success

      expect(File.read(github_output)).not_to be_empty
      expect(get_runners(github_output).sort).to eq((all_runners + ["27-arm64"]).uniq.sort)
    end
  end
end

class DetermineRunnerTestHelper
  @instances = 0

  class << self
    attr_accessor :instances
  end

  attr_reader :number

  def initialize
    self.class.instances += 1
    @number = self.class.instances
  end
end
