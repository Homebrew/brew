# typed: true
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::Setup do
  subject(:setup) { described_class.new }

  describe "#run!" do
    let(:args) { Homebrew::Cmd::TestBotCmd.new(["--only-setup"]).args }
    let(:parent) { mktmpdir/"hb" }

    before do
      stub_const("Homebrew::TestBot::ShorterPrefix::PARENT", parent)
      ENV.delete("GITHUB_REPOSITORY")
    end

    it "is successful", :aggregate_failures do
      expect(setup).to receive(:test)
        .exactly(3)
        .times
        .and_return(instance_double(Homebrew::TestBot::Step, passed?: true))

      expect(setup.run!(args:).passed?).to be(true)
      expect(parent).not_to exist
    end

    it "only ignores a doctor failure when requested" do
      ignore_doctor_failures = []
      step = instance_double(Homebrew::TestBot::Step, passed?: true)
      allow(setup).to receive(:test) do |*arguments, **options|
        ignore_doctor_failures << options[:ignore_failures] if arguments == %w[brew doctor]
        step
      end

      setup.run!(args:)
      ENV["HOMEBREW_TEST_BOT_IGNORE_DOCTOR_FAILURE"] = "1"
      setup.run!(args:)

      expect(ignore_doctor_failures).to eq [false, true]
    end

    it "debugs `brew doctor` when requested" do
      ENV["HOMEBREW_TEST_BOT_VERBOSE_DOCTOR"] = "1"
      setup = described_class.new(dry_run: true)

      expect(setup.run!(args:).command).to eq(%w[brew doctor --debug])
    end

    context "when setting up shorter-prefix trials" do
      let(:args) { Homebrew::Cmd::TestBotCmd.new(%w[--only-setup --test-default-formula]).args }

      before do
        allow(setup).to receive(:test).and_return(instance_double(Homebrew::TestBot::Step, passed?: true))
        ENV["GITHUB_ACTIONS"] = "true"
        ENV.delete("HOMEBREW_TESTS")
        ENV.delete("GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED")
        ENV.delete("RUNNER_ENVIRONMENT")
      end

      it "creates a private directory without sudo", :aggregate_failures do
        expect(SystemCommand).not_to receive(:sudo_available?)
        setup.run!(args:)
        expect(parent.stat.mode & 0777).to eq(0700)
      end

      it "leaves a pre-provisioned directory alone" do
        parent.mkdir
        expect(parent).not_to receive(:mkdir)
        setup.run!(args:)
      end

      it "does not create a directory during a dry run" do
        described_class.new(dry_run: true).run!(args:)
        expect(parent).not_to exist
      end

      it "skips setup for a core pull request with CI-no-bottles" do
        ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-core"
        ENV["GITHUB_EVENT_NAME"] = "pull_request"
        allow(setup).to receive(:github_event_payload).and_return({ "pull_request" => { "number" => 123 } })
        allow(GitHub).to receive(:pull_request_labels).and_return(["CI-no-bottles"])

        setup.run!(args: Homebrew::Cmd::TestBotCmd.new(["--only-setup"]).args)
        expect(parent).not_to exist
      end

      it "warns and continues without sudo outside GitHub Actions", :aggregate_failures do
        ENV.delete("GITHUB_ACTIONS")
        allow(parent).to receive(:mkdir).and_raise(Errno::EACCES)
        expect(SystemCommand).not_to receive(:sudo_available?)
        expect { setup.run!(args:) }.to output(/Warning: Could not create .*Skipping shorter-prefix/).to_stderr
      end

      it "retries with non-interactive sudo on a hosted runner", :aggregate_failures do
        allow(parent).to receive(:mkdir).and_raise(Errno::EACCES)
        allow(SystemCommand).to receive(:sudo_available?).and_return(true)
        expect(SystemCommand).not_to receive(:safe_system)
        expect(SystemCommand).to receive(:quiet_system)
          .with("sudo", "-n", "/usr/bin/install", "-d", "-m", "700", "-o", Process.uid.to_s, parent) do
            Dir.mkdir(parent, 0700)
            true
          end

        expect { setup.run!(args:) }.not_to output.to_stderr
      end

      it "annotates a failure on a self-hosted runner without trying sudo", :aggregate_failures do
        ENV["GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED"] = "1"
        allow(parent).to receive(:mkdir).and_raise(Errno::EACCES)
        expect(SystemCommand).not_to receive(:sudo_available?)
        expect { setup.run!(args:) }.to output(/::warning::Could not create .*Skipping shorter-prefix/).to_stderr
      end

      it "annotates a sudo failure and continues setup", :aggregate_failures do
        allow(parent).to receive(:mkdir).and_raise(Errno::EPERM)
        expect(SystemCommand).not_to receive(:safe_system)
        allow(SystemCommand).to receive_messages(sudo_available?: true, quiet_system: false)
        expect { expect(setup.run!(args:).passed?).to be(true) }
          .to output(/::warning::Could not create .*Skipping shorter-prefix/).to_stderr
      end

      it "annotates an unusable parent without replacing it", :aggregate_failures do
        parent.make_symlink parent.dirname
        expect { setup.run!(args:) }.to output(/::warning::Cannot use .*Skipping shorter-prefix/).to_stderr
        expect(parent).to be_a_symlink
      end
    end
  end
end
