# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::TestRunner do
  sig { returns(Pathname) }
  let(:workdir) { mktmpdir }

  sig { params(options: String).returns(T::Boolean) }
  def run_test_bot(*options)
    args = Homebrew::Cmd::TestBotCmd.new(options).args
    workdir.cd { described_class.run!(nil, git: "git", args:) }
  end

  # Replaces a test phase with a double so that no commands run.
  sig { params(phase: T::Class[Homebrew::TestBot::Test], messages: T.anything).returns(T.anything) }
  def stub_phase(phase, **messages)
    test = instance_double(phase, run!: nil, failed_steps: [], ignored_steps: [], **messages)
    allow(phase).to receive(:new).and_return(test)
    test
  end

  # Cleanup phases are otherwise always built on GitHub Actions.
  before { ENV.delete("GITHUB_ACTIONS") }

  describe "::run!" do
    context "with failed and ignored steps" do
      sig { returns(String) }
      def steps_output
        <<~EOS.chomp
          Warning: 1 failed step ignored
          brew doctor
          Error: 1 failed step!
          brew config
        EOS
      end

      before do
        failed_step = instance_double(Homebrew::TestBot::Step, command_trimmed: "brew config")
        ignored_step = instance_double(Homebrew::TestBot::Step, command_trimmed: "brew doctor")
        stub_phase(Homebrew::TestBot::Setup, failed_steps: [failed_step], ignored_steps: [ignored_step])
      end

      it "fails and reports them", :aggregate_failures do
        expect { expect(run_test_bot("--only-setup")).to be(false) }.to output("#{steps_output}\n").to_stdout
        expect((workdir/"steps_output.txt").read).to eq(steps_output)
      end
    end

    it "passes when the only failed steps were ignored" do
      ignored_step = instance_double(Homebrew::TestBot::Step, command_trimmed: "brew doctor")
      stub_phase(Homebrew::TestBot::Setup, ignored_steps: [ignored_step])

      expect(run_test_bot("--only-setup")).to be(true)
    end

    it "empties formula output files left over from an earlier run" do
      bottle_output = workdir/"bottle_output.txt"
      bottle_output.write("stale")
      stub_phase(Homebrew::TestBot::Formulae, "testing_formulae=": nil, "added_formulae=": nil,
                 "deleted_formulae=": nil, skipped_or_failed_formulae: [])

      run_test_bot("--only-formulae", "--skip-dependents", "--testing-formulae=testball")

      expect(bottle_output.read).to be_empty
    end

    it "tests the dependents of the tested formulae, without those that were skipped or failed",
       :aggregate_failures do
      stub_phase(Homebrew::TestBot::Formulae, "testing_formulae=": nil, "added_formulae=": nil,
                 "deleted_formulae=": nil, skipped_or_failed_formulae: ["failed"])
      dependents = stub_phase(Homebrew::TestBot::FormulaeDependents)

      expect(dependents).to receive(:testing_formulae=).with(["testball", "failed"])
      expect(dependents).to receive(:skipped_or_failed_formulae=).with(["failed"])
      expect(dependents).to receive(:tested_formulae=).with(["testball", "failed"])

      run_test_bot("--only-formulae", "--testing-formulae=testball,failed")
    end

    context "when only testing formulae dependents" do
      sig { returns(T.anything) }
      let!(:dependents) do
        stub_phase(Homebrew::TestBot::FormulaeDependents, "testing_formulae=": nil, "tested_formulae=": nil)
      end

      it "skips the formulae given as skipped or failed" do
        expect(dependents).to receive(:skipped_or_failed_formulae=).with(["failed"])

        run_test_bot("--only-formulae-dependents", "--testing-formulae=testball",
                     "--skipped-or-failed-formulae=failed")
      end

      it "skips the formulae an earlier run recorded as skipped or failed" do
        (workdir/"skipped_or_failed_formulae-#{Utils::Bottles.tag}.txt").write("failed,skipped\n")

        expect(dependents).to receive(:skipped_or_failed_formulae=).with(["failed", "skipped"])

        run_test_bot("--only-formulae-dependents", "--testing-formulae=testball")
      end
    end

    it "fetches the bottles of the formulae being tested" do
      bottles_fetch = stub_phase(Homebrew::TestBot::BottlesFetch)

      expect(bottles_fetch).to receive(:testing_formulae=).with(["testball"])

      run_test_bot("--only-bottles-fetch", "--testing-formulae=testball")
    end

    it "cleans up before the tests only once when given several arguments" do
      cleanup_before = stub_phase(Homebrew::TestBot::CleanupBefore)

      expect(cleanup_before).to receive(:run!).once

      run_test_bot("--cleanup", "--only-cleanup-before", "first", "last")
    end

    it "cleans up after the tests only once when given several arguments" do
      cleanup_after = stub_phase(Homebrew::TestBot::CleanupAfter)

      expect(cleanup_after).to receive(:run!).once

      run_test_bot("--cleanup", "--only-cleanup-after", "first", "last")
    end

    it "does not clean up unless requested" do
      expect(Homebrew::TestBot::CleanupBefore).not_to receive(:new)

      run_test_bot("--only-cleanup-before")
    end
  end
end
