# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot do
  before do
    allow(OS).to receive(:kernel_name).and_return("Linux")
    allow(Hardware::CPU).to receive(:arch).and_return(:arm64)
  end

  describe "::runner_os_title" do
    it "is the name of the kernel" do
      expect(described_class.runner_os_title).to eq("Linux")
    end
  end

  describe "::runner_os_title_with_arch" do
    it "adds the CPU architecture" do
      expect(described_class.runner_os_title_with_arch).to eq("Linux arm64")
    end
  end

  describe Homebrew::TestBot::TestFormulae do
    describe "#previous_run_artifact_specifier" do
      test_each(%w[dependents_ubuntu-22.04 dependents_linux-arm64]) do |artifact|
        it "matches the #{artifact} artifact of a Linux runner" do
          test_formulae = described_class.new(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)

          expect(File.fnmatch?("dependents{,_#{test_formulae.previous_run_artifact_specifier}*}", artifact,
                               File::FNM_EXTGLOB)).to be(true)
        end
      end

      it "does not match the artifact of a macOS runner" do
        test_formulae = described_class.new(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)

        expect(File.fnmatch?("dependents{,_#{test_formulae.previous_run_artifact_specifier}*}", "dependents_macos-15",
                             File::FNM_EXTGLOB)).to be(false)
      end
    end
  end

  describe Homebrew::TestBot::CleanupBefore do
    describe "#cleanup_github_actions_hosted_runner" do
      sig { returns(T::Array[String]) }
      def preinstalled = %w[/usr/local/include/node/ /opt/pipx_bin/ansible-config]

      before do
        ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
        ENV.delete("GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED")
        ENV["TMPDIR"] = mktmpdir.to_s
        allow(SystemCommand).to receive(:sudo_available?).and_return(true)
        # Whatever the machine that runs the tests has at these paths is neither read nor changed.
        allow_any_instance_of(Pathname).to receive(:symlink?).and_wrap_original do |symlink, *|
          preinstalled.exclude?(symlink.receiver.to_s) && symlink.call
        end
        allow_any_instance_of(Pathname).to receive(:exist?).and_wrap_original do |exist, *|
          preinstalled.include?(exist.receiver.to_s) || exist.call
        end
      end

      it "moves what `brew doctor` complains about aside with sudo" do
        cleanup = described_class.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)

        cleanup.cleanup_github_actions_hosted_runner

        expect(cleanup.steps.map { |step| step.command.first(3) })
          .to eq(preinstalled.map { |path| ["sudo", "mv", path] })
      end
    end
  end
end
