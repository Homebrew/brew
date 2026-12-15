# typed: true
# frozen_string_literal: true

RSpec.describe Test::Helper::IntegrationTest do
  subject(:helper) { Object.new.extend(described_class) }

  let(:status) { instance_double(Process::Status) }

  before do
    allow(helper).to receive(:command_id).and_return("integration-command")
  end

  around do |example|
    (HOMEBREW_PREFIX/"bin").mkpath
    example.run
  ensure
    FileUtils.rm_rf [HOMEBREW_PREFIX/"bin", HOMEBREW_PREFIX/"Library/Homebrew"]
  end

  it "copies an executable Homebrew entry point into the test prefix" do
    FileUtils.touch HOMEBREW_PREFIX/"bin/brew"
    brew_sh_path = Pathname(helper.test_prefix_brew_sh)

    expect([brew_sh_path.symlink?, brew_sh_path.executable?, brew_sh_path.read])
      .to eq([false, true, HOMEBREW_BREW_FILE.read])
  end

  it "writes a test formula without loading the package API" do
    allow(Homebrew::API::Internal).to receive(:fetch_packages_api!).and_raise("unexpected API lookup")

    expect(helper.setup_test_formula("testball")).to be_a_file
  end

  context "with Ruby integration commands" do
    let(:captured_env) { {} }

    before do
      allow(Open3).to receive(:capture3) do |env, *_args|
        captured_env.replace(env)
        ["", "", status]
      end

      helper.brew "help"
    end

    it "disables Sorbet checking" do
      expect(captured_env.slice("HOMEBREW_SORBET_RUNTIME", "HOMEBREW_SORBET_RECURSIVE"))
        .to eq("HOMEBREW_SORBET_RUNTIME" => nil, "HOMEBREW_SORBET_RECURSIVE" => nil)
    end
  end

  context "with integration coverage" do
    let(:captured_command) { [] }

    before do
      ENV["HOMEBREW_TESTS_COVERAGE"] = "1"

      allow(Open3).to receive(:capture3) do |_env, *command|
        captured_command.replace(command.map(&:to_s))
        ["", "", status]
      end

      helper.brew "help"
    end

    it "uses the lightweight recorder" do
      expect([
        captured_command.any? { |arg| arg.include?("integration_coverage") },
        captured_command.any? { |arg| arg.include?("simplecov_start") },
      ]).to eq([true, false])
    end
  end
end
