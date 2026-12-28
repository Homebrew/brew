# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot do
  context "when sudo is disabled" do
    before do
      ENV["HOMEBREW_NO_SUDO"] = "1"
      ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
      ENV["GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED"] = "1"
    end

    it "cleans writable paths without sudo" do
      cleanup = Class.new(Homebrew::TestBot::CleanupBefore) do
        sig { void }
        def cleanup_github_actions_hosted_runner
          T.bind(self, Homebrew::TestBot::CleanupBefore)
          delete_or_move([Pathname(Dir.mktmpdir)], sudo: true)
        end
      end.new

      expect(cleanup).not_to receive(:test)

      cleanup.cleanup_github_actions_hosted_runner
    end
  end

  describe Homebrew::TestBot::CleanupAfter do
    # Regression test: checkout_branch_if_needed, reset_if_needed, and clean_if_needed
    # expect a String (repository path). Passing HOMEBREW_REPOSITORY (Pathname) would cause
    # "Parameter 'repository': Expected type String, got type Pathname" in strict typing.
    describe "#run!" do
      sig { returns(Homebrew::TestBot::CleanupAfter) }
      let!(:cleanup) do
        described_class.new(
          tap:       CoreTap.instance,
          git:       "git",
          dry_run:   true,
          fail_fast: false,
          verbose:   false,
        )
      end

      before do
        # Stub to avoid actual filesystem and process operations.
        allow(FileUtils).to receive(:chmod_R)
        allow(cleanup).to receive_messages(info_header: nil, delete_or_move: nil, test: nil)
        allow(cleanup).to receive(:repository).and_return(Pathname.new("/nonexistent_#{SecureRandom.hex(8)}"))
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        allow(Keg).to receive(:must_be_writable_directories).and_return([])
        allow(Pathname).to receive(:glob).and_return([])
      end

      it "passes a String to checkout_branch_if_needed, reset_if_needed, and clean_if_needed when tap is set",
         :aggregate_failures do
        expect(cleanup).to receive(:checkout_branch_if_needed).with(String)
        expect(cleanup).to receive(:reset_if_needed).with(String)
        expect(cleanup).to receive(:clean_if_needed).with(String)

        args = double(test_default_formula?: false, local?: false)
        with_env("HOMEBREW_GITHUB_ACTIONS" => nil, "GITHUB_ACTIONS" => nil) { cleanup.run!(args:) }
      end
    end
  end

  describe Homebrew::TestBot::CleanupBefore do
    context "with preinstalled cask records" do
      sig { returns(Homebrew::TestBot::CleanupBefore) }
      let(:cleanup) { described_class.new }

      before do
        stub_const("HOMEBREW_CASKROOM", Cask::Caskroom.path)
        cleanup
        (HOMEBREW_CASKROOM/"gcloud-cli").mkpath
        (HOMEBREW_CASKROOM/"session-manager-plugin").mkpath
        allow(cleanup).to receive(:delete_or_move)
      end

      it "cleans all records", :needs_macos do
        expect(cleanup).to receive(:delete_or_move).with([
          HOMEBREW_CASKROOM/"gcloud-cli",
          HOMEBREW_CASKROOM/"session-manager-plugin",
        ])

        cleanup.cleanup_github_actions_hosted_runner
      end
    end

    describe "#run!" do
      sig { returns(Tap) }
      def tap = Tap.fetch("thirdparty", "foo")

      sig { returns(Homebrew::TestBot::CleanupBefore) }
      subject(:cleanup) { described_class.new(tap: tap, git: "git", dry_run: true, fail_fast: false, verbose: false) }

      before do
        tap.path.mkpath
        allow(cleanup).to receive(:test_header)
        allow(cleanup).to receive(:cleanup_shared) { FileUtils.rm_f Homebrew::Trust.trust_file }

        ENV["HOMEBREW_USER_CONFIG_HOME"] = "#{workdir}/.homebrew"
      end

      after do
        Homebrew::Trust.clear!(:tap)
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
      end

      sig { returns(Pathname) }
      let(:workdir) { mktmpdir }

      it "restores trust for the tap being tested after cleanup" do
        workdir.cd do
          Homebrew::Trust.trust!(:tap, tap)
          cleanup.run!(args: double)
          expect([Homebrew::Trust.trust_file, Homebrew::Trust.trusted_tap?(tap)]).to match([exist, be(true)])
        end
      end
    end

    describe "#untap_untrusted_taps" do
      it "does not untap the tap being tested" do
        current_tap = instance_double(Tap, name: "current/tap", path: HOMEBREW_TAP_DIRECTORY/"current/homebrew-tap")
        other_tap = instance_double(Tap, name: "other/tap")
        cleanup = described_class.new(
          tap:       current_tap,
          git:       "git",
          dry_run:   true,
          fail_fast: false,
          verbose:   false,
        )
        allow(Homebrew::Trust).to receive(:untrusted_taps).and_return([current_tap, other_tap])

        expect(cleanup).to receive(:test).with("brew", "untap", "--force", "other/tap")

        cleanup.untap_untrusted_taps
      end
    end
  end
end
