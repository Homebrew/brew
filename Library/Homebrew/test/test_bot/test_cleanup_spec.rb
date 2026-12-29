# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot do
  # Creates a repository whose working tree matches `origin/main`.
  sig { params(path: Pathname).returns(T::Array[String]) }
  def init_repository(path)
    path.mkpath
    git = ["git", "-C", path.to_s]
    Utils.safe_popen_read(*git, "init", "-b", "main")
    Utils.safe_popen_read(*git, "add", "-A")
    Utils.safe_popen_read(*git, "commit", "--allow-empty", "-m", "Initial commit")
    Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/main", "HEAD")
    git
  end

  sig { returns(Pathname) }
  def other_tap_path = HOMEBREW_TAP_DIRECTORY/"thirdparty/homebrew-other"

  sig { params(test: Homebrew::TestBot::Test).returns(T::Array[String]) }
  def commands(test) = test.steps.map { |step| step.command.join(" ") }

  sig { params(options: String).returns(Homebrew::Cmd::TestBotCmd::Args) }
  def test_bot_args(*options) = Homebrew::Cmd::TestBotCmd.new(options).args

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

    context "with taps that are Git repositories" do
      sig { returns(Homebrew::TestBot::CleanupAfter) }
      subject(:cleanup) { described_class.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false) }

      before do
        %w[GITHUB_ACTIONS HOMEBREW_GITHUB_ACTIONS GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED].each { |key| ENV.delete(key) }
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        init_repository(CoreTap.instance.path)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "removes stale pull request locks and gc logs from every tap" do
        init_repository(other_tap_path)
        stale_files = [CoreTap.instance.path, other_tap_path].flat_map do |repository|
          [repository/".git/refs/remotes/origin/pr/1/merge.lock", repository/".git/gc.log"]
        end
        stale_files.each { |file| write_test_file(file, "") }

        cleanup.run!(args: test_bot_args)

        expect(stale_files).to all(not_to_exist)
      end

      it "leaves an unchanged tap alone and finishes with `brew cleanup`" do
        init_repository(other_tap_path)

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup))
          .to exclude(a_string_including(other_tap_path.to_s)).and end_with("brew cleanup --prune=3")
      end

      it "restores a tap with local changes to its default branch" do
        tracked_file = write_test_file(other_tap_path/"tracked.rb", "# original")
        git = init_repository(other_tap_path)
        Utils.safe_popen_read(*git, "switch", "-c", "topic")
        tracked_file.write("# changed")

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup)).to include("git -C #{other_tap_path} checkout -f main",
                                             "git -C #{other_tap_path} reset --hard origin/main")
      end

      it "removes untracked files from a tap" do
        init_repository(other_tap_path)
        write_test_file(other_tap_path/"untracked.rb", "# untracked")

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup)).to include(
          "git -C #{other_tap_path} clean -ff -dx --exclude=/*.bottle*.* --exclude=/Library/Taps " \
          "--exclude=/Library/Homebrew/vendor",
        )
      end

      it "checks out the default branch of the tap's remote, even if its name contains a slash" do
        git = init_repository(other_tap_path)
        Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/release/stable", "HEAD")
        Utils.safe_popen_read(*git, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/stable")

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup)).to include("git -C #{other_tap_path} checkout -f release/stable")
      end

      it "prunes taps when Git reports too many unreachable objects" do
        init_repository(other_tap_path)
        allow(Utils).to receive(:safe_popen_read).and_call_original
        allow(Utils).to receive(:safe_popen_read).with(/ gc --auto /)
                                                 .and_return("warning: run 'git prune' to remove them.\n")

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup))
          .to include("git -C #{CoreTap.instance.path} prune", "git -C #{other_tap_path} prune")
      end

      it "removes symlinked taps" do
        linked_tap = HOMEBREW_TAP_DIRECTORY/"thirdparty/homebrew-linked"
        linked_tap.dirname.mkpath
        FileUtils.ln_s mktmpdir, linked_tap

        cleanup.run!(args: test_bot_args)

        expect(linked_tap).not_to be_a_symlink
      end

      it "only runs on a hosted runner when testing the default formula", :aggregate_failures do
        ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"

        expect { cleanup.run!(args: test_bot_args) }.not_to output.to_stdout
        expect { cleanup.run!(args: test_bot_args("--test-default-formula")) }
          .to output(/Running CleanupAfter#run!/).to_stdout
      end

      it "removes the temporary home and logs after a local run" do
        home = mktmpdir
        logs = mktmpdir
        ENV["HOMEBREW_HOME"] = home.to_s
        ENV["HOMEBREW_LOGS"] = logs.to_s

        cleanup.run!(args: test_bot_args("--local"))

        expect([home, logs]).to all(not_to_exist)
      end

      it "kills processes still running from the Cellar, forcibly if they survive" do
        pgrep = ["pgrep", "-f", HOMEBREW_CELLAR.to_s]
        allow(SystemCommand).to receive(:quiet_system).with(*pgrep).and_return(true)
        allow(cleanup).to receive(:sleep)
        allow(cleanup).to receive(:system).and_call_original
        allow(cleanup).to receive(:system).with(*pgrep).and_return(true)

        cleanup.run!(args: test_bot_args)

        expect(commands(cleanup)).to start_with("pkill -f #{HOMEBREW_CELLAR}", "pkill -9 -f #{HOMEBREW_CELLAR}")
      end
    end

    context "with the repository in a subdirectory of the prefix" do
      sig { returns(Homebrew::TestBot::CleanupAfter) }
      subject(:cleanup) { described_class.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false) }

      sig { returns(Pathname) }
      let(:prefix) { mktmpdir.realpath }

      before do
        %w[GITHUB_ACTIONS HOMEBREW_GITHUB_ACTIONS GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED].each { |key| ENV.delete(key) }
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        init_repository(CoreTap.instance.path)
        stub_const("HOMEBREW_PREFIX", prefix)
        stub_const("HOMEBREW_REPOSITORY", prefix/"Homebrew")
        allow(Keg).to receive(:must_be_writable_directories).and_return([prefix/"bin", prefix/"etc", prefix/"lib"])
      end

      it "purges everything but Homebrew's own files from the prefix on a self-hosted runner", :aggregate_failures do
        ENV.update("HOMEBREW_GITHUB_ACTIONS" => "1", "GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED" => "1")
        kept_paths = %w[Homebrew/README bin/brew etc/.keepme lib/libosxfuse.dylib var/homebrew/.keepme work/log]
        purged_paths = %w[bin/tool lib/libfoo.dylib share/doc/foo/README var/homebrew/linked/foo]
        (kept_paths + purged_paths).each { |path| write_test_file(prefix/path, "") }

        (prefix/"work").cd { cleanup.run!(args: test_bot_args) }

        expect(kept_paths.map { |path| prefix/path }).to all(exist)
        expect([*purged_paths, "share"].map { |path| prefix/path }).to all(not_to_exist)
      end

      it "restores access to unreadable files and removes dangling symlinks", :aggregate_failures do
        unreadable_file = write_test_file(prefix/"share/unreadable", "")
        unreadable_file.chmod(0000)
        dangling_symlink = prefix/"lib/libfuse.dylib"
        dangling_symlink.dirname.mkpath
        FileUtils.ln_s prefix/"lib/missing.dylib", dangling_symlink

        cleanup.run!(args: test_bot_args)

        expect(unreadable_file.stat.mode & 0600).to eq(0600)
        expect(dangling_symlink).not_to be_a_symlink
      end
    end
  end

  describe Homebrew::TestBot::CleanupBefore do
    context "when running on a hosted GitHub Actions runner", :trust_store do
      sig { returns(Homebrew::TestBot::CleanupBefore) }
      subject(:cleanup) { described_class.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false) }

      before do
        ENV.delete("GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED")
        ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
        ENV["TMPDIR"] = mktmpdir.to_s
        stub_const("HOMEBREW_CASKROOM", Cask::Caskroom.path)
        allow(SystemCommand).to receive(:sudo_available?).and_return(true)
        # A dry run still deletes symlinks, so keep it away from the real paths a hosted runner cleans.
        allow(FileUtils).to receive(:rm_f)
        init_repository(CoreTap.instance.path)
        init_repository(other_tap_path)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "untaps untrusted taps, moves them aside and only prunes the prefix", :aggregate_failures do
        mktmpdir.cd { cleanup.run!(args: test_bot_args) }

        expect(commands(cleanup)).to include("brew untap --force thirdparty/other", "brew cleanup --prune-prefix")
        expect(commands(cleanup)).not_to include("brew cleanup --prune=3")
        expect(other_tap_path).not_to exist
      end
    end

    describe "#cleanup_github_actions_hosted_runner", :needs_macos do
      sig { returns(Homebrew::TestBot::CleanupBefore) }
      subject(:cleanup) { described_class.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false) }

      sig { returns(String) }
      def framework = "/Library/Frameworks/Mono.framework"

      before do
        ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
        ENV["TMPDIR"] = mktmpdir.to_s
        stub_const("HOMEBREW_CASKROOM", Cask::Caskroom.path)
        allow(SystemCommand).to receive(:sudo_available?).and_return(true)
        # A dry run still deletes symlinks, so keep it away from the real paths a hosted runner cleans.
        allow(FileUtils).to receive(:rm_f)
        allow_any_instance_of(Pathname).to receive(:exist?).and_wrap_original do |exist, *|
          exist.receiver.to_s == framework || exist.call
        end
      end

      it "moves preinstalled frameworks aside with sudo on a hosted runner" do
        ENV.delete("GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED")

        cleanup.cleanup_github_actions_hosted_runner

        expect(commands(cleanup)).to include(a_string_starting_with("sudo mv #{framework} "))
      end

      it "deletes preinstalled frameworks with sudo on a self-hosted runner" do
        ENV["GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED"] = "1"

        cleanup.cleanup_github_actions_hosted_runner

        expect(commands(cleanup)).to contain_exactly(a_string_matching(/\Asudo rm -rf .*#{framework}/))
      end
    end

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
