# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/sh"

RSpec.describe Homebrew::DevCmd::Sh do
  it_behaves_like "parseable arguments"

  it "runs a shell with the Homebrew environment", :integration_test do
    expect { brew "sh", "SHELL" => which("true") }
      .to output(/This shell uses Homebrew's build environment/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "with installed formulae", :needs_macos do
    sig { returns(T::Array[Formula]) }
    let(:keg_only_unlinked_and_linked) do
      %w[keg-only unlinked linked].map do |name|
        formula(name) do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/#{name}-1.0"
          keg_only "it is only a test" if name != "linked"
        end
      end
    end

    before do
      stub_const("ENV", ENV.to_hash.extend(EnvActivation))
      keg_only_unlinked_and_linked.values_at(0, 2).each { it.opt_prefix.mkpath }
      allow(DevelopmentTools).to receive(:installed?).and_return(true)
      allow(Formula).to receive(:installed).and_return(keg_only_unlinked_and_linked)
      allow(Homebrew::Diagnostic).to receive(:checks)
      allow(SystemCommand).to receive(:safe_system)
    end

    it "builds against the keg-only ones that have an opt prefix" do
      described_class.new(["--cmd=true"]).run

      expect(ENV.deps).to eq(keg_only_unlinked_and_linked.first(1))
    end
  end

  context "when passed --ruby" do
    before do
      ENV["SHELL"] = "/bin/zsh"
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(SystemCommand).to receive(:safe_system)
    end

    it "sets up Homebrew's Ruby gems on the PATH" do
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(setup_path: true)

      described_class.new(["--ruby", "--cmd=true"]).run
    end

    it "runs the command passed to --cmd in the preferred shell" do
      expect(SystemCommand).to receive(:safe_system).with("/bin/zsh", "-c", "bundle exec rubocop")

      described_class.new(["--ruby", "--cmd=bundle exec rubocop"]).run
    end

    it "runs a named script with the preferred shell" do
      expect(SystemCommand).to receive(:safe_system).with("/bin/zsh", "script.sh")

      described_class.new(["--ruby", "script.sh"]).run
    end

    it "starts an interactive shell with the `brew ruby` prompt and a notice about the Ruby environment" do
      ENV["SHELL"] = shell = which("true").to_s
      expect(Utils::Shell).to receive(:shell_with_prompt)
        .with("brew ruby", preferred_path: shell, notice: /configured to use Homebrew's Ruby environment/)
        .and_return(shell)

      described_class.new(["--ruby"]).run
    end
  end
end
