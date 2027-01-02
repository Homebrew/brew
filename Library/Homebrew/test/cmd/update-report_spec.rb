# typed: true
# frozen_string_literal: true

require "cmd/update-report"
require "formula_versions"
require "utils/link"
require "yaml"
require "cmd/shared_examples/args_parse"
require "cmd/shared_examples/reinstall_pkgconf_if_needed"

RSpec.describe Homebrew::Cmd::UpdateReport do
  it_behaves_like "parseable arguments"

  it_behaves_like "reinstall_pkgconf_if_needed"

  it "links to the donations section" do
    allow(Homebrew::Settings).to receive(:read).with("donationmessage").and_return("false")

    expect { described_class.new([]).donation_message }
      .to output(include("https://github.com/Homebrew/brew#-donations")).to_stdout
  end

  # Simulate update.sh after a redirected fetch has advanced HEAD and origin/<branch>.
  def setup_redirected_tap(name)
    tap = Tap.fetch("allowed", name)
    tap.path.mkpath
    system "git", "-C", tap.path.to_s, "init"
    system "git", "-C", tap.path.to_s, "remote", "add", "origin", "https://allowed.example/homebrew-#{name}"
    (tap.path/"before").write("before")
    system "git", "-C", tap.path.to_s, "add", "--all"
    system "git", "-C", tap.path.to_s, "commit", "-q", "-m", "before"
    before_revision = Utils.popen_read("git", "-C", tap.path.to_s, "rev-parse", "HEAD").chomp
    (tap.path/"after").write("after")
    system "git", "-C", tap.path.to_s, "add", "--all"
    system "git", "-C", tap.path.to_s, "commit", "-q", "-m", "after"
    branch = Utils.popen_read("git", "-C", tap.path.to_s, "symbolic-ref", "--short", "HEAD").chomp
    system "git", "-C", tap.path.to_s, "update-ref", "refs/remotes/origin/#{branch}", "HEAD"
    system "git", "-C", tap.path.to_s, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/#{branch}"
    [tap, before_revision, branch]
  end

  def report_redirects(*taps, destination: "https://github.com/Homebrew")
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write(taps.map do |tap|
      "#{tap.path}\t#{destination}/homebrew-#{tap.repository}\n"
    end.join)
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)
    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
  end

  def run_quiet_update_report
    with_env(
      HOMEBREW_UPDATE_BEFORE: "a" * 40,
      HOMEBREW_UPDATE_AFTER:  "a" * 40,
      HOMEBREW_UPDATE_TEST:   "1",
    ) { described_class.new(["--quiet"]).run }
  end

  it "refuses an update revision that is not a Git revision" do
    expect do
      with_env(
        HOMEBREW_UPDATE_BEFORE: "--output=/tmp/x",
        HOMEBREW_UPDATE_AFTER:  "a" * 40,
        HOMEBREW_UPDATE_TEST:   "1",
      ) { described_class.new(["--quiet"]).run }
    end.to raise_error(SystemExit)
      .and output(/update-report should not be called directly!/).to_stderr_from_any_process
  end

  context "with duplicate redirect records" do
    let(:redirected_remotes_file) { mktmpdir/"redirected-remotes" }

    let(:tap) { instance_double(Tap, repository_var_suffix: "_OLD_HOMEBREW_FOO") }

    let(:update_report) { described_class.new(["--quiet"]) }

    let(:redirect_request) do
      receive(:apply_redirected_remote!).with("https://github.com/new/homebrew-foo.git", quiet: true).once do
        allow(tap).to receive(:repository_var_suffix).and_return("_NEW_HOMEBREW_FOO")
      end
    end

    before do
      redirected_remotes_file.write("/tmp/homebrew-foo\thttps://github.com/new/homebrew-foo.git\n" * 2)
      allow(Tap).to receive(:from_path).with("/tmp/homebrew-foo").and_return(tap)
      ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
      ENV["HOMEBREW_UPDATE_BEFORE_OLD_HOMEBREW_FOO"] = "123"
      ENV["HOMEBREW_UPDATE_AFTER_OLD_HOMEBREW_FOO"] = "456"
    end

    it "copies update revisions once", :aggregate_failures do
      expect(tap).to redirect_request
      update_report.apply_redirected_remotes
      expect(ENV.fetch("HOMEBREW_UPDATE_BEFORE_NEW_HOMEBREW_FOO")).to eq("123")
      expect(ENV.fetch("HOMEBREW_UPDATE_AFTER_NEW_HOMEBREW_FOO")).to eq("456")
    end
  end

  def expect_rolled_back(tap, revision, branch)
    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp).to eq(revision)
    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/remotes/origin/#{branch}").chomp)
      .to eq(revision)
  end

  it "does not roll back a redirect without a valid pre-update revision" do
    tap = Tap.fetch("foo/bar")
    ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = "not-a-revision"
    expect(Utils).not_to receive(:popen_read)

    described_class.new([]).rollback_redirect(tap, tap.repository_var_suffix)
  end

  context "with a redirect outside the allowlist" do
    let(:redirected_tap) { setup_redirected_tap("foo") }

    before do
      tap, before_revision, = redirected_tap
      report_redirects(tap, destination: "https://attacker.example")
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
      allow(Homebrew::EnvConfig).to receive(:allowed_taps).and_return("https://allowed.example/homebrew-foo")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "refuses the redirect and restores both revisions", :aggregate_failures do
      tap, = redirected_tap
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)
      expect_rolled_back(*redirected_tap)
      expect(Utils.popen_read("git", "-C", tap.path, "config", "remote.origin.url").chomp)
        .to eq("https://allowed.example/homebrew-foo")
    end

    context "with detached HEAD" do
      before do
        tap, _, branch = redirected_tap
        # Detached HEAD makes `symbolic-ref HEAD` empty, so the rollback must fall back to origin/HEAD.
        system "git", "-C", tap.path.to_s, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/#{branch}"
        system "git", "-C", tap.path.to_s, "checkout", "-q", "--detach", "HEAD"
      end

      it "rolls back the remote-tracking ref" do
        expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)
        expect_rolled_back(*redirected_tap)
      end
    end
  end

  context "when rolling back a denied redirect" do
    let!(:test_tap) do
      tap, before_revision, = setup_redirected_tap("dirty")
      (tap.path/"before").write("local edit")
      (tap.path/"notes").write("untracked")
      report_redirects(tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
      tap
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "preserves local changes", :aggregate_failures do
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)

      expect([(test_tap.path/"before").read, (test_tap.path/"notes").read]).to eq(["local edit", "untracked"])
    end
  end

  context "when rolling back a denied redirect with local changes that no longer apply" do
    before do
      tap, before_revision, = setup_redirected_tap("unrestorable")
      (tap.path/"after").write("local edit")
      report_redirects(tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "names the stash that holds them" do
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit).and output(
        /Rollback stash \h{40} contains the interrupted working tree\. Inspect it before applying\.$/,
      ).to_stderr_from_any_process
    end
  end

  context "when rolling back a denied redirect with local changes that Git does not stash" do
    let!(:redirected_tap) do
      tap, before_revision, = setup_redirected_tap("unstashed")
      (tap.path/"notes").write("untracked")
      report_redirects(tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
      allow(SystemCommand).to receive(:safe_system).and_call_original
      allow(SystemCommand).to receive(:safe_system).with(
        "git", "-C", tap.path.to_s, "-c", "core.hooksPath=#{File::NULL}", "stash", "push", "--include-untracked", "-q"
      )
      tap
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "keeps the updated revision and reports the failed rollback", :aggregate_failures do
      updated_revision = redirected_tap.git_head

      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit).and output(
        %r{Could not roll back allowed/unstashed: Could not stash local changes in #{redirected_tap.path} before},
      ).to_stderr_from_any_process
      expect(Utils.popen_read("git", "-C", redirected_tap.path, "rev-parse", "HEAD").chomp).to eq(updated_revision)
    end
  end

  context "when a renaming redirect is denied and rolled back" do
    let(:tabfile) { HOMEBREW_CELLAR/"redirected-formula/1.0/INSTALL_RECEIPT.json" }

    before do
      tap, before_revision, = setup_redirected_tap("receipts")

      tabfile.dirname.mkpath
      tab = Tab.empty
      tab.tabfile = tabfile
      tab.tap = tap
      tab.write
      report_redirects(tap, destination: "https://github.com/newowner")
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "leaves receipts on the old tap", :aggregate_failures do
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)

      expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("allowed/receipts")
    end
  end

  context "with a developer branch checked out" do
    let(:branch_revisions) do
      tap, before_revision, branch = setup_redirected_tap("branch")
      system "git", "-C", tap.path.to_s, "checkout", "-q", "-b", "my-work", before_revision
      (tap.path/"work").write("developer commit")
      system "git", "-C", tap.path.to_s, "add", "work"
      system "git", "-C", tap.path.to_s, "commit", "-q", "-m", "work"
      work_revision = Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp
      report_redirects(tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
      ENV["HOMEBREW_UPDATE_BRANCH#{tap.repository_var_suffix}"] = branch
      [tap, branch, work_revision, before_revision]
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "rolls back the updated branch without rewinding the developer branch", :aggregate_failures do
      tap, branch, work_revision, before_revision = branch_revisions
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)
      expect(["HEAD", "refs/heads/#{branch}", "refs/remotes/origin/#{branch}"].map do |ref|
        Utils.popen_read("git", "-C", tap.path, "rev-parse", ref).chomp
      end).to eq([work_revision, before_revision, before_revision])
    end
  end

  describe "#warn_if_branch_not_updated" do
    subject(:warn_if_branch_not_updated) do
      described_class.new([]).warn_if_branch_not_updated(tap.name, tap.git_repository, updated_revision)
    end

    let(:redirected_tap) { setup_redirected_tap("branch") }
    let(:tap) { redirected_tap.fetch(0) }
    let(:before_revision) { redirected_tap.fetch(1) }
    let!(:updated_revision) { tap.git_head }

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "warns when another branch is checked out" do
      system "git", "-C", tap.path.to_s, "checkout", "-q", "-b", "my-work", before_revision

      expect { warn_if_branch_not_updated }.to output("Warning: allowed/branch is on branch 'my-work'\n").to_stderr
    end

    it "does not warn when the updated branch is checked out" do
      expect { warn_if_branch_not_updated }.not_to output.to_stderr
    end

    shared_context "when running the report" do
      before do
        allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(true)
        allow(Homebrew::Settings).to receive_messages(read: "1.0.0", write: nil)
      end
    end

    context "when running the report with an auto-update report" do
      subject(:update_report) { described_class.new(["--auto-update"]) }

      include_context "when running the report"

      let(:branch_warning) do
        receive(:warn_if_branch_not_updated)
          .with("Homebrew/brew", an_instance_of(GitRepository), "d" * 40)
          .ordered
      end

      before do
        allow(Utils).to receive(:popen_read).and_return("1.0.0\n")
        ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
        ENV["HOMEBREW_UPDATE_AFTER"] = "d" * 40

        allow(update_report).to receive(:puts)
      end

      it "warns about Homebrew/brew between the report and the blank line", :aggregate_failures do
        expect(update_report).to receive(:puts).with(/^No changes to formulae/).ordered
        expect(update_report).to branch_warning
        expect(update_report).to receive(:puts).with(no_args).ordered

        update_report.run
      end
    end

    context "when running the report with no reported updates" do
      include_context "when running the report"

      before do
        system "git", "-C", tap.path.to_s, "checkout", "-q", "-b", "my-work", before_revision
        system "git", "-C", tap.path.to_s, "remote", "remove", "origin"
        ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
        ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
        ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
        ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = updated_revision
      end

      it "warns about the tap", :aggregate_failures do
        update_report = described_class.new([])
        allow(update_report).to receive(:puts)

        expect(update_report).to receive(:puts).with("Already up-to-date.").ordered
        expect(update_report).to receive(:opoo).with("allowed/branch is on branch 'my-work'").ordered

        update_report.run
      end
    end

    context "when running the report with a new release" do
      include_context "when running the report"

      before do
        allow(Homebrew::Settings).to receive(:read).and_return("true")
        allow(Homebrew::Settings).to receive(:read).with("latesttag").and_return("1.0.0")
        allow(Utils).to receive(:popen_read).and_return("1.0.1\n")
        allow(Homebrew::Bootsnap).to receive(:prewarm!)
        ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
        ENV["HOMEBREW_UPDATE_AFTER"] = "d" * 40
      end

      def run_update_report(*args)
        update_report = described_class.new(args)
        allow(update_report).to receive(:warn_if_branch_not_updated)
        update_report.run
      end

      it "puts one blank line before and after the changelog when auto-updating" do
        expect { run_update_report("--auto-update") }.to output(end_with(<<~EOS)).to_stderr_from_any_process
          No changes to formulae or casks.

          The 1.0.1 changelog can be found at:
            https://github.com/Homebrew/brew/releases/tag/1.0.1

        EOS
      end

      it "puts one blank line between a failed tap update and the changelog when auto-updating" do
        ENV["HOMEBREW_MISSING_REMOTE_REF_DIRS"] = tap.path.to_s

        expect { run_update_report("--auto-update") }.to output(end_with(<<~EOS)).to_stderr_from_any_process
          The branches may have been renamed or deleted. Run `brew tap --repair`.

          The 1.0.1 changelog can be found at:
            https://github.com/Homebrew/brew/releases/tag/1.0.1

        EOS
      end

      it "puts one blank line before the changelog of a manual update" do
        expect { run_update_report }.to output(end_with(<<~EOS)).to_stderr_from_any_process
          No changes to formulae or casks.

          The 1.0.1 changelog can be found at:
            https://github.com/Homebrew/brew/releases/tag/1.0.1
        EOS
      end

      it "links to the release notes of a new major or minor release" do
        allow(Utils).to receive(:popen_read).and_return("1.1.0\n")

        expect { run_update_report }.to output(end_with(<<~EOS)).to_stderr_from_any_process
          No changes to formulae or casks.

          The 1.1.0 release notes are available on the Homebrew Blog:
            https://brew.sh/blog/1.1.0
        EOS
      end
    end
  end

  context "when local and upstream edits conflict" do
    subject(:redirected_tap) { setup_redirected_tap("conflict") }

    let(:tap) { redirected_tap.fetch(0) }
    let(:user_stash) { Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/stash").chomp }
    let(:update_report) { described_class.new(["--quiet"]) }
    let(:rollback_error) do
      receive(:odie).with(satisfy do |message|
        rollback_stash = Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/stash").chomp
        message.include?(user_stash) && message.include?(rollback_stash)
      end).and_raise(SystemExit)
    end

    def branch = redirected_tap.fetch(2)

    def before_revision = redirected_tap.fetch(1)

    before do
      (tap.path/"before").write("local edit")
      system "git", "-C", tap.path.to_s, "stash", "push", "-q"
      (tap.path/"before").write("upstream edit")
      system "git", "-C", tap.path.to_s, "commit", "-q", "-am", "upstream"
      system "git", "-C", tap.path.to_s, "update-ref", "refs/remotes/origin/#{branch}", "HEAD"
      system "git", "-C", tap.path.to_s, "stash", "pop", "-q"

      user_stash

      report_redirects(tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
      ENV["HOMEBREW_UPDATE_BRANCH#{tap.repository_var_suffix}"] = branch
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "rolls back a denied redirect after a conflicted stash pop", :aggregate_failures do
      expect(update_report).to rollback_error
      expect { update_report.run }.to raise_error(SystemExit)
      expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp).to eq(before_revision)
    end
  end

  context "with a locked repository" do
    let(:locked_repository) { setup_redirected_tap("locked") }

    let!(:clean_repository) do
      locked_tap, locked_before, = locked_repository
      clean_tap, clean_before, = setup_redirected_tap("clean")
      (locked_tap.path/".git/index.lock").write("")
      report_redirects(locked_tap, clean_tap)
      ENV["HOMEBREW_UPDATE_BEFORE#{locked_tap.repository_var_suffix}"] = locked_before
      ENV["HOMEBREW_UPDATE_BEFORE#{clean_tap.repository_var_suffix}"] = clean_before
      [clean_tap, clean_before]
    end

    let(:update_report) { described_class.new(["--quiet"]) }

    let(:rollback_failure) do
      locked_tap, locked_before, = locked_repository
      receive(:odie).with(
        a_string_including(locked_before, "git -C #{locked_tap.path.to_s.shellescape} reset --hard #{locked_before}"),
      ).and_raise(SystemExit)
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "continues rolling back other taps", :aggregate_failures do
      clean_tap, clean_before = clean_repository
      expect(update_report).to rollback_failure
      expect { update_report.run }.to raise_error(SystemExit)
      expect(Utils.popen_read("git", "-C", clean_tap.path, "rev-parse", "HEAD").chomp).to eq(clean_before)
    end
  end

  context "with multiple denied redirects" do
    let(:redirects) { %w[foo bar].map { |name| setup_redirected_tap(name) } }

    before do
      report_redirects(*redirects.map(&:first), destination: "https://attacker.example")
      redirects.each { |tap, revision, _| ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = revision }
      allow(Homebrew::EnvConfig).to receive(:allowed_taps)
        .and_return("https://allowed.example/homebrew-foo https://allowed.example/homebrew-bar")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed" }

    it "rolls back every denied tap", :aggregate_failures do
      expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)
      redirects.each { |tap, revision, branch| expect_rolled_back(tap, revision, branch) }
    end
  end

  def cask_metadata(caskroom, token, extension)
    caskroom/token/".metadata/1.0/20250101000000.000/Casks/#{token}.#{extension}"
  end

  context "with installed Ruby and internal JSON cask metadata" do
    let(:caskroom) { mktmpdir/"Caskroom" }
    let(:rb_caskfile) { cask_metadata(caskroom, "local-caffeine", "rb") }
    let(:uninstall_flight_caskfile) { cask_metadata(caskroom, "with-uninstall-preflight", "rb") }
    let(:receiptless_caskfile) { cask_metadata(caskroom, "receiptless-cask", "rb") }
    let(:internal_json_caskfile) { cask_metadata(caskroom, "api-cask", "internal.json") }

    before do
      write_test_file(rb_caskfile, <<~RUBY)
        cask "local-caffeine" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/local-caffeine.zip"
          name "Local Caffeine"
          homepage "https://example.com/local-caffeine"
          app "Caffeine.app"
        end
      RUBY
      write_test_file(uninstall_flight_caskfile, <<~RUBY)
        cask "with-uninstall-preflight" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/with-uninstall-preflight.zip"
          name "With Uninstall Preflight"
          homepage "https://example.com/with-uninstall-preflight"
          app "With Uninstall Preflight.app"

          uninstall_preflight do
            # do nothing
          end
        end
      RUBY
      write_test_file(receiptless_caskfile, <<~RUBY)
        cask "receiptless-cask" do
          version "1.0"
          sha256 :no_check
          url "https://example.com/receiptless-cask.zip"
          name "Receipt-less Cask"
          homepage "https://example.com/receiptless-cask"
          app "Receipt-less Cask.app"

          uninstall quit: "com.example.receiptless-cask"
          zap trash: "~/Library/Preferences/com.example.receiptless-cask.plist"
        end
      RUBY
      (caskroom/"local-caffeine/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "1.0" },
        "uninstall_artifacts" => [{ "app" => ["Caffeine.app"] }],
      })
      write_test_file(internal_json_caskfile, JSON.pretty_generate({
        "homepage"      => "https://example.com/api-cask",
        "names"         => ["API Cask"],
        "raw_artifacts" => [[":app", ["API Cask.app"]]],
        "sha256"        => "no_check",
        "url_args"      => ["https://example.com/api-cask.zip"],
        "version"       => "1.0",
      }))
      (caskroom/"api-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "1.0" },
        "uninstall_artifacts" => [{ "app" => ["API Cask.app"] }],
      })

      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
      allow(Homebrew::EnvConfig).to receive_messages(developer?: false, disable_load_formula?: true,
                                                     no_install_from_api?: true)
    end

    it "retains the installed source when Prism cannot preserve uninstall steps" do
      rb_caskfile.write(rb_caskfile.read.sub(/^end$/, <<~RUBY))
          uninstall_postflight_steps do
            raise "unexpected uninstall"
          end
        end
      RUBY
      run_quiet_update_report
      expect(rb_caskfile).to exist
    end

    it "retains unreadable Ruby even when the receipt lists artifacts" do
      rb_caskfile.write('raise "unexpected Ruby"')
      run_quiet_update_report
      expect(rb_caskfile).to exist
    end

    it "migrates supported Caskroom Ruby and internal JSON metadata to JSON for all users" do
      json_caskfile = rb_caskfile.sub_ext(".json")
      receiptless_json_caskfile = receiptless_caskfile.sub_ext(".json")
      api_caskfile = internal_json_caskfile.dirname/"api-cask.json"
      run_quiet_update_report

      loaded_cask = Cask::CaskLoader.load_from_installed_caskfile(json_caskfile)
      loaded_api_cask = Cask::CaskLoader.load_from_installed_caskfile(api_caskfile)
      expect([
        rb_caskfile.exist?,
        JSON.parse(json_caskfile.read).keys,
        loaded_cask.version.to_s,
        loaded_cask.artifacts.grep(Cask::Artifact::App).count,
        uninstall_flight_caskfile.exist?,
        uninstall_flight_caskfile.sub_ext(".json").exist?,
        Cask::CaskLoader.load_from_installed_caskfile(uninstall_flight_caskfile).uninstall_flight_blocks?,
        receiptless_caskfile.exist?,
        JSON.parse(receiptless_json_caskfile.read).fetch("artifacts"),
        Cask::CaskLoader.load_from_installed_caskfile(receiptless_json_caskfile).artifacts_list(uninstall_only: true),
        internal_json_caskfile.exist?,
        JSON.parse(api_caskfile.read).keys,
        loaded_api_cask.loaded_from_internal_api?,
        loaded_api_cask.artifacts.grep(Cask::Artifact::App).count,
      ]).to eq([
        false,
        [],
        "1.0",
        1,
        true,
        false,
        true,
        false,
        [
          { "uninstall" => [{ "quit" => "com.example.receiptless-cask" }] },
          { "app" => ["Receipt-less Cask.app"] },
          { "zap" => [{ "trash" => "~/Library/Preferences/com.example.receiptless-cask.plist" }] },
        ],
        [
          { uninstall: [{ quit: "com.example.receiptless-cask" }] },
          { app: ["Receipt-less Cask.app"] },
          { zap: [{ trash: "~/Library/Preferences/com.example.receiptless-cask.plist" }] },
        ],
        false,
        [],
        false,
        1,
      ])
    end
  end

  context "with installed formula metadata" do
    before do
      allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)
    end

    def installed_source(body = "", tap: "homebrew/core", spec: "stable")
      keg = HOMEBREW_CELLAR/"demo/1.0"
      write_test_file(keg/AbstractTab::FILENAME, { source: { tap:, spec: } }.to_json)
      write_test_file(keg/".brew/demo.rb", <<~RUBY)
        class Demo < Formula
          url "https://example.org/demo-1.0.tar.gz"
          #{body}
        end
      RUBY
    end

    it "migrates the installed core version once without loading Ruby", :aggregate_failures do
      source = installed_source('test { raise "test code" }')
      write_test_file(CoreTap.instance.new_formula_path("demo"), 'raise "tap source"')
      2.times { run_quiet_update_report }

      expect(source).not_to exist
      expect(source.sub_ext(".json").read).not_to include("test code")
      expect(Formulary.from_keg(Keg.new(source.dirname.parent)).version.to_s).to eq("1.0")
    end

    it "leaves dynamic Ruby untouched without running it", :aggregate_failures do
      marker = mktmpdir/"executed"
      source = installed_source("File.write(#{marker.to_s.inspect}, 'ran')")
      run_quiet_update_report

      expect(marker).not_to exist
      expect(source).to exist
      expect(source.sub_ext(".json")).not_to exist
    end

    it "quietly skips a keg in use by another process", :aggregate_failures do
      source = installed_source
      FormulaLock.new("demo").with_lock do
        expect { described_class.new([]).migrate_cellar_formulae_to_json }.not_to output.to_stderr
      end
      expect(source).to exist
    end

    it "preserves third-party recipes" do
      source = installed_source(tap: "user/repo")
      run_quiet_update_report

      expect(source).to exist
    end

    it "preserves HEAD recipes" do
      source = installed_source(spec: "head")
      run_quiet_update_report

      expect(source).to exist
    end

    it "preserves existing JSON", :aggregate_failures do
      source = installed_source
      json = write_test_file(source.sub_ext(".json"), "{}")
      run_quiet_update_report

      expect(source).to exist
      expect(json.read).to eq("{}")
    end

    it "skips symlinked metadata directories", :aggregate_failures do
      source = installed_source
      other = mktmpdir/"metadata"
      source.dirname.rename(other)
      source.dirname.make_symlink(other)
      run_quiet_update_report

      expect(other/"demo.rb").to exist
      expect(other/"demo.json").not_to exist
    end

    it "rolls back the JSON if deleting the old file fails", :aggregate_failures do
      source = installed_source
      stub_const("HOMEBREW_CELLAR", HOMEBREW_CELLAR.dup)
      allow(HOMEBREW_CELLAR).to receive(:glob).and_call_original
      allow(HOMEBREW_CELLAR).to receive(:glob).with("*/*/.brew/*.rb").and_return([source])
      allow(source).to receive(:unlink).and_raise(Errno::EACCES)

      expect { described_class.new([]).migrate_cellar_formulae_to_json }.to output(/Failed to migrate/).to_stderr
      expect(source).to exist
      expect(source.sub_ext(".json")).not_to exist
    end

    it "preserves an installed formula with a different version" do
      source = installed_source("revision 1")
      run_quiet_update_report

      expect(source).to exist
    end

    test_each(['service { run [opt_bin/"demo"] }', 'def caveats = "demo"', "def post_install; end",
               'post_install_steps { mkdir_p "demo", base: :var }']) do |block|
      it "preserves a legacy recipe containing #{block}" do
        source = installed_source(block)
        run_quiet_update_report

        expect(source).to exist
      end
    end
  end

  context "with cask metadata backups from interrupted upgrades" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    let!(:caskfile) { caskroom/"example/.metadata/2.0/20250101000000.000/Casks/example.json" }

    let!(:backup_caskfile) { caskroom/"example/.metadata/1.0.upgrading/20240101000000.000/Casks/example.json" }

    before do
      caskfile.dirname.mkpath
      caskfile.write('{"version":"2.0","name":"Example"}')
      write_test_file(backup_caskfile, "{}")
      (caskroom/"example/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "2.0" },
        "uninstall_artifacts" => [{ "app" => ["Example.app"] }],
      })
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
    end

    it "skips the backups", :aggregate_failures do
      expect do
        2.times { described_class.new([]).migrate_caskroom_caskfiles_to_json }
      end.not_to output.to_stderr
      expect([JSON.parse(caskfile.read), backup_caskfile.read]).to eq([{}, "{}"])
    end
  end

  context "with cask metadata whose migration fails" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    it "warns that it was not migrated" do
      caskfile = write_test_file(cask_metadata(caskroom, "unwritable", "json"), "{}")
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
      allow(Cask::Caskroom).to receive(:migrate_caskfile_to_json).with(caskfile).and_raise(Errno::EACCES)

      expect { described_class.new([]).migrate_caskroom_caskfiles_to_json }
        .to output("Warning: Failed to migrate #{caskfile} to JSON metadata: Permission denied\n").to_stderr
    end
  end

  context "with cask metadata from older versions" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    let!(:caskfile) { caskroom/"test-cask/.metadata/2.0/20250201000000.000/Casks/test-cask.rb" }

    let!(:old_caskfile) { cask_metadata(caskroom, "test-cask", "json") }

    before do
      caskfile.dirname.mkpath
      caskfile.write <<~RUBY
        cask "test-cask" do
          version "2.0"
          app "Test.app"
        end
      RUBY
      write_test_file(old_caskfile, "{}")
      (caskroom/"test-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "2.0" },
        "uninstall_artifacts" => [{ "app" => ["Test.app"] }],
      })
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
    end

    it "skips the older metadata", :aggregate_failures do
      expect { described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json }.not_to output.to_stderr
      expect([
        caskfile.exist?,
        JSON.parse(caskfile.sub_ext(".json").read),
        old_caskfile.read,
      ]).to eq([false, {}, "{}"])
    end
  end

  context "without following old token symlinks" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    let!(:caskfile) do
      write_test_file(caskroom/"new-cask/.metadata/2.0/20250101000000.000/Casks/new-cask.rb", <<~RUBY)
        cask "new-cask" do
          version "2.0"
          app "New.app"
        end
      RUBY
    end

    it "migrates renamed Cask metadata", :aggregate_failures do
      (caskroom/"new-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "2.0" },
        "uninstall_artifacts" => [{ "app" => ["New.app"] }],
      })
      FileUtils.ln_s "new-cask", caskroom/"old-cask"
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)

      expect { described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json }.not_to output.to_stderr
      expect([caskfile.exist?, JSON.parse(caskfile.sub_ext(".json").read)]).to eq([false, {}])
    end
  end

  context "with different migrated cask metadata" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    let(:caskfile) { cask_metadata(caskroom, "mismatched", "rb") }

    let!(:json_caskfile) { caskfile.sub_ext(".json") }

    before do
      caskfile.dirname.mkpath
      caskfile.write <<~RUBY
        cask "mismatched" do
          version "2.0"
          sha256 :no_check
          url "https://example.com/mismatched.zip"
          name "Mismatched"
          homepage "https://example.com/mismatched"
          app "Mismatched.app"
        end
      RUBY
      (caskroom/"mismatched/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "1.0" },
        "uninstall_artifacts" => [{ "app" => ["Wrong.app"] }],
      })
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
      allow(Homebrew::EnvConfig).to receive_messages(developer?: false, disable_load_formula?: true,
                                                     no_install_from_api?: true)
    end

    it "repairs the metadata" do
      2.times { run_quiet_update_report }
      migrated_cask = Cask::CaskLoader.load_from_installed_caskfile(json_caskfile)
      expect([
        caskfile.exist?,
        JSON.parse(json_caskfile.read),
        migrated_cask.version.to_s,
        migrated_cask.artifacts_list(uninstall_only: true),
      ]).to eq([
        false,
        {
          "version"   => "2.0",
          "artifacts" => [{ "app" => ["Mismatched.app"] }],
        },
        "2.0",
        [{ app: ["Mismatched.app"] }],
      ])
    end
  end

  context "with existing JSON metadata" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    let!(:caskfile) { write_test_file(caskroom/"stubbed/.metadata/1.0/20250101000000.000/Casks/stubbed.json", "{}") }

    before do
      allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
      allow(Homebrew::EnvConfig).to receive_messages(developer?: false, disable_load_formula?: true,
                                                     no_install_from_api?: true)
      allow(Cask::CaskLoader::FromNameLoader).to receive(:try_new).and_call_original
    end

    it "repairs the metadata once", :aggregate_failures do
      expect(Cask::CaskLoader::FromNameLoader).to receive(:try_new).once.with("stubbed", warn: false).and_return(
        instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new("stubbed") { app "Stubbed.app" }),
      )

      2.times { run_quiet_update_report }
      expect(JSON.parse(caskfile.read)).to eq({ "artifacts" => [{ "app" => ["Stubbed.app"] }] })
    end
  end

  context "with cask metadata from earlier Homebrew versions" do
    let(:caskroom) { Cask::Caskroom.path }

    let(:pre_receipt_stubbed_cask) { Cask::Cask.new("pre-receipt-stubbed") { app "Pre Receipt Stubbed.app" } }

    let(:loader) { instance_double(Cask::CaskLoader::FromAPILoader, load: pre_receipt_stubbed_cask) }

    before do
      # The fixture holds installed metadata byte-for-byte as older Homebrew versions wrote it.
      FileUtils.cp_r TEST_FIXTURE_DIR/"cask/aged_caskroom", caskroom
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original

      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("pre-receipt-stubbed").and_return(loader)
    end

    it "converts pre-receipt Ruby casks and preserves their artifacts" do
      described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json
      pre_receipt_rb_caskfile = cask_metadata(caskroom, "pre-receipt-rb", "rb")
      pre_receipt_rb_json_caskfile = pre_receipt_rb_caskfile.sub_ext(".json")
      migrated_rb_cask = Cask::CaskLoader.load_from_installed_caskfile(pre_receipt_rb_json_caskfile)
      expect([
        pre_receipt_rb_caskfile.exist?,
        JSON.parse(pre_receipt_rb_json_caskfile.read),
        migrated_rb_cask.version.to_s,
        migrated_rb_cask.artifacts_list(uninstall_only: true),
      ]).to eq([
        false,
        { "artifacts" => [{ "app" => ["Pre Receipt Rb.app"] }] },
        "1.0",
        [{ app: ["Pre Receipt Rb.app"] }],
      ])
    end

    it "restores stubbed pre-receipt artifacts", :aggregate_failures do
      expect(Cask::CaskLoader::FromAPILoader).to receive(:try_new).once.with("pre-receipt-stubbed").and_return(loader)
      described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json
      pre_receipt_stubbed_caskfile = cask_metadata(caskroom, "pre-receipt-stubbed", "json")
      expect(JSON.parse(pre_receipt_stubbed_caskfile.read))
        .to eq({ "artifacts" => [{ "app" => ["Pre Receipt Stubbed.app"] }] })
    end

    it "loads receipt-era stub artifacts from the receipt" do
      described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json
      receipt_era_stub_caskfile = cask_metadata(caskroom, "receipt-era-stub", "json")
      receipt_era_stub_cask = Cask::CaskLoader.load_from_installed_caskfile(receipt_era_stub_caskfile)
      expect([
        JSON.parse(receipt_era_stub_caskfile.read),
        receipt_era_stub_cask.artifacts_list(uninstall_only: true),
      ]).to eq([
        {},
        [{ app: ["Receipt Era Stub.app"] }],
      ])
    end

    it "converts internal JSON and preserves artifacts" do
      described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json
      internal_json_caskfile = cask_metadata(caskroom, "internal-json", "internal.json")
      migrated_internal_caskfile = internal_json_caskfile.dirname/"internal-json.json"
      migrated_internal_cask = Cask::CaskLoader.load_from_installed_caskfile(migrated_internal_caskfile)
      expect([
        internal_json_caskfile.exist?,
        JSON.parse(migrated_internal_caskfile.read),
        migrated_internal_cask.artifacts_list(uninstall_only: true),
      ]).to eq([
        false,
        {},
        [{ app: ["Internal JSON.app"] }],
      ])
    end

    it "retains Ruby definitions containing uninstall flight blocks" do
      described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json
      uninstall_flight_caskfile = cask_metadata(caskroom, "uninstall-flight-block", "rb")
      expect([
        uninstall_flight_caskfile.exist?,
        uninstall_flight_caskfile.sub_ext(".json").exist?,
        Cask::CaskLoader.load_from_installed_caskfile(uninstall_flight_caskfile).uninstall_flight_blocks?,
      ]).to eq([
        true,
        false,
        true,
      ])
    end
  end

  describe Reporter do
    sig { returns(Reporter) }
    subject(:reporter) { reporter_class.new(tap) }

    let(:tap) { CoreTap.instance }
    let(:reporter_class) do
      Class.new(described_class) do
        def initialize(tap)
          @tap = tap

          ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = "1" * 40
          ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = "b" * 40

          super
        end
      end
    end
    let(:hub) { ReporterHub.new }

    def perform_update(fixture_name = "")
      allow(Formulary).to receive(:factory).and_return(instance_double(Formula, pkg_version: "1.0"))
      allow(FormulaVersions).to receive(:new).and_return(instance_double(FormulaVersions, formula_at_revision: "2.0"))

      diff = YAML.load_file("#{TEST_FIXTURE_DIR}/updater_fixture.yaml")[fixture_name]
      allow(reporter).to receive(:diff).and_return(diff || "")

      hub.add(reporter) if reporter.updated?
    end

    specify "without revision variable" do
      ENV.delete_if { |k, _v| k.start_with? "HOMEBREW_UPDATE" }

      expect do
        described_class.new(tap)
      end.to raise_error(Reporter::ReporterRevisionUnsetError)
    end

    specify "with a revision variable that is not a Git revision" do
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = "--output=/tmp/x"
      ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = "a" * 40

      expect do
        described_class.new(tap)
      end.to raise_error(Reporter::ReporterRevisionInvalidError)
    end

    specify "without any changes" do
      perform_update
      expect(hub).to be_empty
    end

    specify "without Formula changes" do
      perform_update("update_git_diff_output_without_formulae_changes")

      expect([hub.select_formula_or_cask(:M), hub.select_formula_or_cask(:A), hub.select_formula_or_cask(:D)])
        .to all(be_empty)
    end

    specify "with Formula changes" do
      perform_update("update_git_diff_output_with_formulae_changes")

      expect([hub.select_formula_or_cask(:M), hub.select_formula_or_cask(:A)])
        .to eq([%w[xar yajl], %w[antiword bash-completion ddrescue dict lua]])
    end

    specify "with removed Formulae" do
      perform_update("update_git_diff_output_with_removed_formulae")

      expect(hub.select_formula_or_cask(:D)).to eq(%w[libgsasl])
    end

    specify "with changed file type", :aggregate_failures do
      perform_update("update_git_diff_output_with_changed_filetype")

      expect(hub.select_formula_or_cask(:M)).to eq(%w[elixir])
      expect(hub.select_formula_or_cask(:A)).to eq(%w[libbson])
      expect(hub.select_formula_or_cask(:D)).to eq(%w[libgsasl])
    end

    specify "with renamed Formula", :aggregate_failures do
      allow(tap).to receive(:formula_renames).and_return("cv" => "progress")
      perform_update("update_git_diff_output_with_formula_rename")

      expect(hub.select_formula_or_cask(:A)).to be_empty
      expect(hub.select_formula_or_cask(:D)).to be_empty
      expect(hub.renamed_formulae).to eq([["cv", "progress"]])
    end

    shared_context "when updating a Tap other than the core Tap" do
      let(:tap) { Tap.fetch("foo", "bar") }

      before do
        (tap.path/"Formula").mkpath
      end

      after do
        FileUtils.rm_r(tap.path.parent)
      end
    end

    context "when updating a Tap other than the core Tap" do
      include_context "when updating a Tap other than the core Tap"

      specify "with restructured Tap" do
        perform_update("update_git_diff_output_with_restructured_tap")

        expect([hub.select_formula_or_cask(:A), hub.select_formula_or_cask(:D), hub.renamed_formulae])
          .to all(be_empty)
      end

      specify "with renamed Formula and restructured Tap", :aggregate_failures do
        allow(tap).to receive(:formula_renames).and_return("xchat" => "xchat2")
        perform_update("update_git_diff_output_with_formula_rename_and_restructuring")

        expect(hub.select_formula_or_cask(:A)).to be_empty
        expect(hub.select_formula_or_cask(:D)).to be_empty
        expect(hub.renamed_formulae).to eq([%w[foo/bar/xchat foo/bar/xchat2]])
      end

      specify "with simulated 'homebrew/php' restructuring" do
        perform_update("update_git_diff_simulate_homebrew_php_restructuring")

        expect([hub.select_formula_or_cask(:A), hub.select_formula_or_cask(:D), hub.renamed_formulae])
          .to all(be_empty)
      end

      specify "with Formula changes", :aggregate_failures do
        perform_update("update_git_diff_output_with_tap_formulae_changes")

        expect(hub.select_formula_or_cask(:A)).to eq(%w[foo/bar/lua])
        expect(hub.select_formula_or_cask(:M)).to eq(%w[foo/bar/git])
        expect(hub.renamed_formulae).to be_empty
      end
    end

    context "when updating a Tap other than the core Tap with a formula migrated to a cask in the same tap" do
      include_context "when updating a Tap other than the core Tap"

      before do
        # Setup a tap with both formulae and casks
        (tap.path/"Formula").mkpath
        (tap.path/"Casks").mkpath
        (tap.path/"tap_migrations.json").write <<~JSON
          { "old-formula": "foo/bar/new-cask" }
        JSON

        # Mock that the tap has a cask with the migration target name
        allow(tap).to receive(:cask_tokens).and_return(["new-cask"])

        reporter_instance = reporter_class.new(tap)
        allow(reporter_instance).to receive(:report).and_return({ D: ["foo/bar/old-formula"] })
      end

      specify "handles the migration" do
        # Verify the migration would be detected as formula-to-cask migration
        expect(tap).to have_attributes(
          tap_migrations: eq({ "old-formula" => "foo/bar/new-cask" }),
          cask_tokens:    include("new-cask"),
        )
      end

      it "reports the removed formula as migrated rather than deleted" do
        allow(reporter).to receive(:diff).and_return("D\tFormula/old-formula.rb\nA\tFormula/new-formula.rb\n")

        expect(reporter.report.slice(:A, :D, :T))
          .to eq({ A: ["foo/bar/new-formula"], D: [], T: ["foo/bar/old-formula"] })
      end
    end

    describe "#ensure_trusted_tap_installed!" do
      let(:other_tap) { Tap.fetch("foo", "bar") }

      before { allow(other_tap).to receive(:installed?).and_return(false) }

      it "recommends trusting just the migrated package then migrating a rename", :aggregate_failures do
        expect(other_tap).not_to receive(:ensure_installed!)
        expect { reporter.ensure_trusted_tap_installed!("oldfoo", "newfoo", other_tap) }
          .to output(%r{brew trust foo/bar/newfoo.*brew migrate oldfoo}m).to_stderr
      end

      it "recommends a reinstall for an unchanged-name tap migration" do
        expect { reporter.ensure_trusted_tap_installed!("foo", "foo", other_tap) }
          .to output(/brew reinstall foo/).to_stderr
      end

      it "taps a trusted tap" do
        allow(other_tap).to receive(:official?).and_return(true)
        expect(other_tap).to receive(:ensure_installed!)
        reporter.ensure_trusted_tap_installed!("foo", "foo", other_tap)
      end
    end

    describe "#ensure_trusted_migration_target!" do
      it "refuses to install an untrusted migration target", :aggregate_failures do
        allow(Homebrew::Trust).to receive(:trusted?).with(:formula, "foo/bar/payload").and_return(false)

        expect do
          expect(reporter.ensure_trusted_migration_target!(:formula, "foo/bar/payload")).to be(false)
        end.to output(%r{not trusted.*brew trust --formula foo/bar/payload}mi).to_stderr
      end
    end

    def stub_cask_migration_report
      allow(reporter).to receive_messages(system: true, report: { D: [], DC: ["foo/bar/old-cask"], T: [] })
    end

    shared_context "with a migrating tap" do
      let(:tap) { Tap.fetch("foo", "bar") }

      before do
        tap.path.mkpath
      end

      after do
        FileUtils.rm_r(tap.path.parent)
      end
    end

    def install_old_formula_from_tap
      receipt = HOMEBREW_CELLAR/"old-formula/1.0/INSTALL_RECEIPT.json"
      receipt.dirname.mkpath
      tab = Tab.empty
      tab.tabfile = receipt
      tab.tap = tap
      tab.write
      receipt
    end

    it "ignores removed packages without a migration entry" do
      allow(tap).to receive(:tap_migrations).and_return({})
      expect(reporter).not_to receive(:system)

      reporter.migrate_tap_entry("removed")
    end

    it "ignores packages with an empty rack" do
      allow(tap).to receive(:tap_migrations).and_return({ "foo" => "homebrew/cask/foo" })
      allow(reporter).to receive(:report).and_return({})
      (HOMEBREW_CELLAR/"foo").mkpath

      expect { reporter.migrate_tap_entry("foo") }.not_to raise_error
    end

    describe "#migrate_tap_migration with a formula renamed to a cask" do
      include_context "with a migrating tap"

      before do
        allow(reporter).to receive_messages(system: true, report: { D: [], DC: [], T: ["foo/bar/old-formula"] })

        (tap.path/"tap_migrations.json").write '{ "old-formula": "homebrew/cask/new-cask" }'
        (CoreCaskTap.instance.path/"Casks").mkpath
        (HOMEBREW_PREFIX/"Caskroom").mkpath
        install_old_formula_from_tap
      end

      it "installs the cask by its full name" do
        expect(reporter).to receive(:system)
          .with(HOMEBREW_BREW_FILE.to_s, "install", "--cask", "homebrew/cask/new-cask")
        reporter.migrate_tap_migration
      end
    end

    describe "#migrate_tap_migration with a formula replaced by a cask in the same tap" do
      include_context "with a migrating tap"

      it "explains how to switch to the cask when there is no Caskroom" do
        allow(reporter).to receive(:report).and_return({ D: [], DC: [], T: ["foo/bar/old-formula"] })
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "foo/bar/new-cask").and_return(true)
        (tap.path/"tap_migrations.json").write '{ "old-formula": "new-cask" }'
        write_test_file(tap.path/"Casks/new-cask.rb", "")
        install_old_formula_from_tap

        expect { reporter.migrate_tap_migration }.to output(<<~EOS).to_stdout
          ==> foo/bar/old-formula has been migrated from a formula to a cask.
          To uninstall the formula and install the cask, run:
            brew uninstall --formula --force old-formula
            brew tap foo/bar
            brew install --cask foo/bar/new-cask
        EOS
      end
    end

    describe "#migrate_tap_migration with a formula moved to another tap" do
      include_context "with a migrating tap"

      it "records the new tap in the receipt of the installed formula" do
        allow(reporter).to receive(:report).and_return({ D: [], DC: [], T: ["foo/bar/old-formula"] })
        (tap.path/"tap_migrations.json").write '{ "old-formula": "foo/other" }'
        Tap.fetch("foo", "other").path.mkpath
        receipt = install_old_formula_from_tap

        reporter.migrate_tap_migration

        expect(JSON.parse(receipt.read).dig("source", "tap")).to eq("foo/other")
      end
    end

    describe "#migrate_tap_migration with a cask renamed to a formula" do
      include_context "with a migrating tap"

      before do
        allow(reporter).to receive(:system).and_return(true)

        (tap.path/"tap_migrations.json").write '{ "old-cask": "homebrew/core/new-formula" }'
        (HOMEBREW_PREFIX/"Caskroom/old-cask").mkpath
        stub_cask_migration_report
      end

      it "installs the formula by its full name" do
        expect(reporter).to receive(:system)
          .with(HOMEBREW_BREW_FILE.to_s, "install", "--overwrite", "homebrew/core/new-formula")
        reporter.migrate_tap_migration
      end

      it "tells developers why installing the formula failed" do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        allow(reporter).to receive(:system).and_raise(RuntimeError, "install failed")

        expect { reporter.migrate_tap_migration }.to output(/^Error: install failed$/).to_stderr
      end
    end

    shared_context "with an installed cask migrating between taps" do
      include_context "with a migrating tap"

      let(:new_tap) { CoreCaskTap.instance }
      let(:migration_target) { new_tap.name }

      def tabfile = HOMEBREW_PREFIX/"Caskroom/old-cask/.metadata/INSTALL_RECEIPT.json"

      before do
        (tap.path/"tap_migrations.json").write({ "old-cask" => migration_target }.to_json)
        (new_tap.path/"Casks").mkpath
        tabfile.dirname.mkpath
        tab = Cask::Tab.empty
        tab.tabfile = tabfile
        tab.tap = tap
        tab.write
      end
    end

    shared_context "with third-party cask tap fixtures" do
      let(:new_tap) { Tap.fetch("baz", "qux") }

      before do
        (new_tap.path/"Casks/old-cask.rb").write ""
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "baz/qux/old-cask").and_return(true)
      end

      after { FileUtils.rm_r(new_tap.path.parent) }
    end

    describe "#migrate_tap_migration when a cask moves to another cask tap" do
      include_context "with an installed cask migrating between taps"

      before { stub_cask_migration_report }

      it "updates the tap in the installed cask's receipt", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration

        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("homebrew/cask")
      end
    end

    describe "#migrate_tap_migration when a cask changes taps but is installed from a different tap" do
      include_context "with an installed cask migrating between taps"

      before do
        stub_cask_migration_report

        tab = Cask::Tab.from_file(tabfile)
        tab.tap = "other/tap"
        tab.write
      end

      it "skips those casks", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration

        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("other/tap")
      end
    end

    describe "#migrate_tap_migration when a cask moves to another cask tap with untrusted cask targets" do
      include_context "with an installed cask migrating between taps"

      before do
        stub_cask_migration_report

        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "homebrew/cask/old-cask").and_return(false)
      end

      it "skips those targets", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        expect { reporter.migrate_tap_migration }
          .to output(%r{brew trust --cask homebrew/cask/old-cask.*brew reinstall --cask homebrew/cask/old-cask}m)
          .to_stderr
        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("foo/bar")
      end
    end

    describe "#migrate_tap_migration with a fully qualified cask target" do
      include_context "with an installed cask migrating between taps"

      before { stub_cask_migration_report }

      let(:migration_target) { "homebrew/cask/old-cask" }

      it "updates the tap in the installed cask's receipt", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration

        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("homebrew/cask")
      end
    end

    describe "#migrate_tap_migration with a third-party cask target" do
      include_context "with an installed cask migrating between taps"

      before { stub_cask_migration_report }

      include_context "with third-party cask tap fixtures"

      it "updates the tap in the installed cask's receipt", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration

        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("baz/qux")
      end
    end

    shared_context "for #migrate_tap_migration when a third-party cask is renamed" do
      include_context "with an installed cask migrating between taps"

      before do
        (new_tap.path/"Casks/new-cask.rb").write <<~RUBY
          cask "new-cask" do
            version "1.0"
            sha256 :no_check
            url "https://example.com/new-cask.zip"
            app "Example.app"
          end
        RUBY
        caskfile = HOMEBREW_PREFIX/"Caskroom/old-cask/.metadata/1.0/20250101000000.000/Casks/old-cask.json"
        caskfile.dirname.mkpath
        caskfile.write('{"artifacts":[{"app":["Example.app"]}]}')
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, migration_target).and_return(true)
      end

      include_context "with third-party cask tap fixtures"

      let(:migration_target) { "baz/qux/new-cask" }
    end

    describe "#migrate_tap_migration when a third-party cask is renamed" do
      include_context "for #migrate_tap_migration when a third-party cask is renamed"

      before { stub_cask_migration_report }

      it "follows the renamed cask after the source tap is removed", :aggregate_failures do
        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration
        FileUtils.rm_r(tap.path)

        expect([
          JSON.parse(tabfile.read).dig("source", "tap"),
          (HOMEBREW_PREFIX/"Caskroom/old-cask").symlink?,
          Cask::Caskroom.casks.map { |cask| [cask.full_name, cask.url&.to_s] },
        ]).to eq(["baz/qux", true, [["baz/qux/new-cask", "https://example.com/new-cask.zip"]]])
      end
    end

    describe "#migrate_tap_migration when a third-party cask is renamed with later migrations" do
      include_context "for #migrate_tap_migration when a third-party cask is renamed"

      before do
        stub_cask_migration_report

        (new_tap.path/"Casks/another-cask.rb").write ""

        another_tabfile.dirname.mkpath
        another_tabfile.write(tabfile.read)
        allow(tap).to receive(:tap_migrations)
          .and_return("old-cask" => migration_target, "another-cask" => new_tap.name)
        allow(reporter).to receive(:report)
          .and_return({ D: [], DC: ["foo/bar/old-cask", "foo/bar/another-cask"], T: [] })
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "baz/qux/another-cask").and_return(true)
      end

      let(:another_tabfile) { HOMEBREW_PREFIX/"Caskroom/another-cask/.metadata/INSTALL_RECEIPT.json" }

      it "reports a failed token migration and continues", :aggregate_failures do
        allow(FileUtils).to receive(:cp_r).and_raise(Errno::EACCES)

        expect { reporter.migrate_tap_migration }.to output(/Permission denied/).to_stderr
        expect([
          JSON.parse(tabfile.read).dig("source", "tap"),
          JSON.parse(another_tabfile.read).dig("source", "tap"),
        ]).to eq(["foo/bar", "baz/qux"])
      end
    end

    describe "#migrate_tap_migration when a third-party cask is renamed with a destination from another tap" do
      subject(:migration) do
        lambda do
          reporter.migrate_tap_migration
          hub.migrate_cask_renames
        end
      end

      include_context "for #migrate_tap_migration when a third-party cask is renamed"

      def destination_tabfile = HOMEBREW_PREFIX/"Caskroom/new-cask/.metadata/INSTALL_RECEIPT.json"

      let(:receipts) { [tabfile.read, destination_tabfile.read] }

      let(:warning) { %r{installed from another tap.*brew reinstall --cask baz/qux/new-cask}m }

      before do
        stub_cask_migration_report

        destination_tabfile.dirname.mkpath
        destination_tab = Cask::Tab.empty
        destination_tab.tabfile = destination_tabfile
        destination_tab.tap = "other/tap"
        destination_tab.write
        write_test_file(destination_tabfile.dirname/"1.0/20250101000000.000/Casks/new-cask.json", "{}")

        receipts
      end

      it "preserves both receipts and recommends reinstalling", :aggregate_failures do
        expect(Cask::Installer).not_to receive(:new)
        expect(&migration).to output(warning).to_stderr
        expect([tabfile.read, destination_tabfile.read]).to eq(receipts)
      end
    end

    describe "#diff when using the API" do
      subject(:reporter) do
        described_class.new(tap,
                            api_names_txt:        Pathname("formula_names.txt"),
                            api_names_before_txt: Pathname("formula_names_before.txt"),
                            api_dir_prefix:       HOMEBREW_CACHE/"api")
      end

      it "ignore lines that haven't changed", :aggregate_failures do
        expect(Utils).to receive(:popen_read).and_return(<<~DIFF)
          foo
          +bar
          -baz
        DIFF

        expect(reporter.diff).to eq(<<~DIFF.strip)
          A api/bar.rb
          D api/baz.rb
        DIFF
      end

      it "handles moved lines", :aggregate_failures do
        expect(Utils).to receive(:popen_read).and_return(<<~DIFF)
          +baz
          foo
          +bar
          +baz
          -bar
          -baz
        DIFF

        expect(reporter.diff).to eq(<<~DIFF.strip)
          A api/baz.rb
        DIFF
      end
    end
  end

  describe ReporterHub do
    sig { returns(ReporterHub) }
    let(:hub) { described_class.new }
    let(:disabled_formula) do
      f = formula("disabled") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/disabled-1.2.3.tar.gz"
        disable! date: Date.today.to_s, because: :does_not_build
      end
      allow(f).to receive(:outdated_kegs).and_return([instance_double(Keg)])
      f
    end
    let(:disabled_cask) do
      cask = Cask::Cask.new("disabled") do
        version "1.2.3"
        disable! date: Date.today.to_s, because: :fails_gatekeeper_check
      end
      allow(cask).to receive(:installed_version).and_return("1.2.2")
      cask
    end

    before do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      allow(hub).to receive(:select_formula_or_cask).and_return([])
    end

    it "migrates installed cask renames once", :aggregate_failures do
      cask = instance_double(Cask::Cask)

      expect(Cask::Caskroom).to receive(:casks).once.and_return([cask])
      expect(Cask::Migrator).to receive(:migrate_if_needed).with(cask).once

      hub.migrate_cask_renames
    end

    it "dumps new formulae report" do
      allow(hub).to receive(:select_formula_or_cask).with(:A).and_return(["foo", "bar", "baz"])
      allow(hub).to receive(:installed?).and_return(false)
      allow(Homebrew::API::Internal).to receive(:formula_hash) do |name|
        {
          "foo" => { "desc" => "foobly things" },
          "baz" => { "desc" => "baz desc" },
        }[name]
      end
      allow(Homebrew::API).to receive(:fetch_json_api_file).and_raise("unexpected public API lookup")
      expect { hub.dump }.to output(<<~EOS).to_stdout
        ==> New Formulae
        bar
        baz: baz desc
        foo: foobly things
      EOS
    end

    it "dumps new casks report" do
      allow(hub).to receive(:select_formula_or_cask).with(:AC).and_return(["cask1", "cask2", "foo/tap/cask3"])
      allow(hub).to receive(:cask_installed?).and_return(false)
      allow(Homebrew::API::Internal).to receive(:cask_hash) do |token|
        {
          "cask1" => { "desc" => "desc1" },
          "cask3" => { "desc" => "desc3" },
        }[token]
      end
      allow(Homebrew::API).to receive(:fetch_json_api_file).and_raise("unexpected public API lookup")
      allow(Cask::Caskroom).to receive(:any_casks_installed?).and_return(true)
      expect { hub.dump }.to output(<<~EOS).to_stdout
        ==> New Casks
        cask1: desc1
        cask2
        cask3
      EOS
    end

    it "does not dump update details when HOMEBREW_AUTO_UPDATE_QUIET is set during auto-update" do
      ENV["HOMEBREW_AUTO_UPDATE_QUIET"] = "1"
      allow(hub).to receive(:select_formula_or_cask).with(:A).and_return(["foo"])
      allow(hub).to receive(:installed?).and_return(false)

      expect { hub.dump(auto_update: true) }.not_to output.to_stdout
    end

    it "dumps update details when HOMEBREW_AUTO_UPDATE_QUIET is set during an explicit update" do
      ENV["HOMEBREW_AUTO_UPDATE_QUIET"] = "1"
      allow(hub).to receive(:select_formula_or_cask).with(:A).and_return(["foo"])
      allow(hub).to receive_messages(installed?: false, description: nil)

      expect { hub.dump }.to output("==> New Formulae\nfoo\n").to_stdout
    end

    context "when not installing from the API", :cask, :no_api do
      let(:described_formula) do
        formula("described") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/described-1.0"
          desc "Described formula"
        end
      end

      it "describes only the new core formulae that are not installed" do
        allow(hub).to receive(:select_formula_or_cask)
          .with(:A)
          .and_return(%w[unavailable installed foo/bar/tapped described])
        stub_formula_loader described_formula, call_original: true
        (HOMEBREW_CELLAR/"installed").mkpath

        expect { hub.dump }.to output(<<~EOS).to_stdout
          ==> New Formulae
          described: Described formula
          foo/bar/tapped
          unavailable
        EOS
      end

      it "describes only the new core casks that are not installed" do
        allow(hub).to receive(:select_formula_or_cask)
          .with(:AC)
          .and_return(%w[unavailable installed foo/bar/tapped local-transmission])
        allow(Cask::Caskroom).to receive(:casks).and_return([])
        (Cask::Caskroom.path/"installed").mkpath

        expect { hub.dump }.to output(<<~EOS).to_stdout
          ==> New Casks
          tapped
          local-transmission: BitTorrent client
          unavailable
        EOS
      end
    end

    it "dumps deleted installed formulae and casks report" do
      allow(hub).to receive(:select_formula_or_cask).with(:D).and_return(["baz", "foo", "bar"])
      allow(hub).to receive(:installed?).with("baz").and_return(true)
      allow(hub).to receive(:installed?).with("foo").and_return(true)
      allow(hub).to receive(:installed?).with("bar").and_return(true)
      allow(hub).to receive(:select_formula_or_cask).with(:A).and_return([])
      allow(hub).to receive(:select_formula_or_cask).with(:DC).and_return(["cask2", "cask1"])
      allow(hub).to receive(:cask_installed?).with("cask1").and_return(true)
      allow(hub).to receive(:cask_installed?).with("cask2").and_return(true)
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_linux?).and_return(false)
      expect { hub.dump }.to output(<<~EOS).to_stdout
        ==> Deleted Installed Formulae
        bar
        baz
        foo
        ==> Deleted Installed Casks
        cask1
        cask2
      EOS
    end

    it "dumps outdated formulae and casks report" do
      allow(Formula).to receive(:installed).and_return([
        instance_double(Formula, name: "foo", outdated?: true),
        instance_double(Formula, name: "bar", outdated?: true),
        disabled_formula,
      ])
      allow(Cask::Caskroom).to receive(:casks).and_return([
        instance_double(Cask::Cask, token: "baz", outdated?: true),
        instance_double(Cask::Cask, token: "qux", outdated?: true),
        disabled_cask,
      ])
      expect { hub.dump }.to output(<<~EOS).to_stdout
        ==> Outdated Formulae
        bar
        foo
        ==> Outdated Casks
        baz
        qux

        You have 2 outdated formulae and 2 outdated casks installed.
        You can upgrade them with brew upgrade
        or list them with brew outdated.
      EOS
    end

    it "uses singular upgrade and list instructions for one outdated cask" do
      allow(Formula).to receive(:installed).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([
        instance_double(Cask::Cask, token: "foo", outdated?: true),
      ])

      expect { hub.dump }.to output(<<~EOS).to_stdout
        ==> Outdated Casks
        foo

        You have 1 outdated cask installed.
        You can upgrade it with brew upgrade
        or list it with brew outdated.
      EOS
    end

    test_each([false, true]) do |auto_update|
      it "prints nothing when only disabled packages are outdated with auto_update=#{auto_update}" do
        allow(Formula).to receive(:installed).and_return([disabled_formula])
        allow(Cask::Caskroom).to receive(:casks).and_return([disabled_cask])

        expect { hub.dump(auto_update:) }.not_to output.to_stdout
      end
    end

    it "skips the outdated count when auto-updating before a zero-argument upgrade or outdated" do
      ENV["HOMEBREW_AUTO_UPDATE_SKIP_OUTDATED"] = "1"
      allow(Formula).to receive(:installed).and_return([
        instance_double(Formula, name: "foo", outdated?: true),
      ])
      allow(Cask::Caskroom).to receive(:casks).and_return([])
      expect { hub.dump(auto_update: true) }.not_to output.to_stdout
    end

    it "prints nothing if there are no changes" do
      allow(Formula).to receive(:installed).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([])
      expect { hub.dump }.not_to output.to_stdout
    end

    it "merges frozen report arrays" do
      allow(hub).to receive(:select_formula_or_cask).and_call_original
      first_reporter = instance_double(Reporter, report: { A: ["foo"].freeze })
      second_reporter = instance_double(Reporter, report: { A: ["bar"] })

      hub.add(first_reporter)
      hub.add(second_reporter)

      expect(hub.select_formula_or_cask(:A)).to eq(%w[foo bar])
    end
  end

  it "ignores taps without a Git checkout in the update summary" do
    allow(Tap).to receive(:installed).and_return([instance_double(Tap, git?: false)])
    ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
    expect(described_class.new([]).updated_taps(ReporterHub.new)).to be_empty
  end

  describe "#updated_taps" do
    let(:hub) { ReporterHub.new }

    context "with a Git tap", :no_api do
      let(:tap) { Tap.fetch("foo", "bar") }

      def set_update_revisions(before, after)
        ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before
        ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = after
      end

      before do
        git_repository = instance_double(GitRepository, origin_url: "https://github.com/foo/homebrew-bar")
        allow(tap).to receive_messages(git?: true, git_repository:)
        allow(Tap).to receive(:installed).and_return([tap])
      end

      it "reports the changes between the tap's update revisions", :aggregate_failures do
        set_update_revisions("a" * 40, "b" * 40)
        allow(Utils).to receive(:popen_read)
          .with("git", "-C", tap.path, "diff-tree", "-r", "--name-status", "--diff-filter=AMDR", "-M85%",
                "--end-of-options", "a" * 40, "b" * 40)
          .and_return("A\tFormula/new-formula.rb\n")

        expect(described_class.new([]).updated_taps(hub)).to eq(["foo/bar"])
        expect(hub.select_formula_or_cask(:A)).to eq(["foo/bar/new-formula"])
      end

      it "ignores a tap whose revision has not changed" do
        set_update_revisions("a" * 40, "a" * 40)

        expect(described_class.new([]).updated_taps(hub)).to be_empty
      end

      it "tells developers about a tap without update revisions", :aggregate_failures do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        updated_taps = T.let(["unset"], T::Array[String])

        expect { updated_taps = described_class.new([]).updated_taps(hub) }
          .to output(/^Error: HOMEBREW_UPDATE_BEFORE_FOO_HOMEBREW_BAR is unset!$/).to_stderr
        expect(updated_taps).to be_empty
      end
    end

    context "when installing from the API" do
      let(:names_txt) { Homebrew::API::HOMEBREW_CACHE_API/"formula_names.txt" }
      let(:names_before_txt) { Homebrew::API::HOMEBREW_CACHE_API/"formula_names.before.txt" }

      before do
        allow(Tap).to receive(:installed).and_return([])
        # Specs start with a copy of the API cache, which a previous `brew update` may have used.
        names_txt.dirname.glob("*_names{,.before}.txt").each(&:unlink)
        names_txt.write("kept\nnew-formula\n")
      end

      it "keeps the package names to compare them after the next update", :aggregate_failures do
        expect(described_class.new([]).updated_taps(hub)).to be_empty
        expect(names_before_txt.read).to eq("kept\nnew-formula\n")
      end

      it "reports the package names added and removed since the last update", :aggregate_failures do
        names_before_txt.write("kept\nold-formula\n")
        allow(CoreTap.instance).to receive_messages(tap_migrations: {}, formula_renames: {})
        allow(Utils).to receive(:popen_read)
          .with("git", "diff", "--no-ext-diff", names_before_txt, names_txt)
          .and_return("--- a/formula_names.before.txt\n+++ b/formula_names.txt\n kept\n-old-formula\n+new-formula\n")

        expect(described_class.new([]).updated_taps(hub)).to eq(["homebrew/core"])
        expect([hub.select_formula_or_cask(:A), hub.select_formula_or_cask(:D)])
          .to eq([["new-formula"], ["old-formula"]])
      end
    end
  end

  context "when running the report after a tap was updated", :no_api do
    let(:tap) { Tap.fetch("foo", "bar") }
    let(:tap_changes) { "A\tFormula/new-formula.rb\n" }

    before do
      revision = "b" * 40
      git_repository = instance_double(GitRepository, origin_url: "https://github.com/foo/homebrew-bar",
                                                      head_ref:   revision)
      allow(tap).to receive_messages(git?: true, git_repository:, link_completions_and_manpages: nil)
      allow(Tap).to receive(:installed).and_return([tap])
      allow(Utils).to receive(:popen_read).and_return(tap_changes)
      allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
      allow(Homebrew::Settings).to receive(:read).and_return("true")
      allow(Utils::Analytics).to receive(:messages_displayed?).and_return(true)
      ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = "a" * 40
      ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = revision
      ENV["HOMEBREW_UPDATE_BEFORE"] = ENV["HOMEBREW_UPDATE_AFTER"] = "c" * 40
      ENV["HOMEBREW_UPDATE_TEST"] = "1"
    end

    it "lists the tap and its new formulae" do
      expect { described_class.new([]).run }.to output(<<~EOS).to_stderr_from_any_process
        Updated 1 tap (foo/bar).
        ==> New Formulae
        foo/bar/new-formula
      EOS
    end

    it "warns that HOMEBREW_UPDATE_REPORT_ONLY_INSTALLED is now the default behaviour" do
      ENV["HOMEBREW_UPDATE_REPORT_ONLY_INSTALLED"] = "1"

      expect { described_class.new(["--quiet"]).run }.to output(<<~EOS).to_stderr_from_any_process
        Updated 1 tap (foo/bar).
        Warning: HOMEBREW_UPDATE_REPORT_ONLY_INSTALLED is now the default behaviour, so you can unset it from your environment.
      EOS
    end

    context "with an installed formula that was renamed" do
      let(:renamed_formula) { formula("new-name", url: "https://brew.sh/new-name-1.0") }

      before do
        renamed_formula.oldnames = ["old-name"]
        allow(Formula).to receive(:installed).and_return([renamed_formula])
      end

      it "migrates it along with installed casks", :aggregate_failures do
        cask = instance_double(Cask::Cask)
        (HOMEBREW_CELLAR/"old-name/1.0").mkpath
        allow(Cask::Caskroom).to receive(:casks).and_return([cask])
        expect(Cask::Migrator).to receive(:migrate_if_needed).with(cask)
        expect(Migrator).to receive(:migrate_if_needed).with(renamed_formula, force: true)

        expect { described_class.new(["--quiet", "--force"]).run }
          .to output("Updated 1 tap (foo/bar).\n").to_stderr_from_any_process
      end

      it "removes its empty old rack instead of migrating it", :aggregate_failures do
        (HOMEBREW_CELLAR/"old-name").mkpath
        expect(Migrator).not_to receive(:migrate_if_needed)

        expect { described_class.new(["--quiet"]).run }
          .to output("Updated 1 tap (foo/bar).\n").to_stderr_from_any_process
        expect(HOMEBREW_CELLAR/"old-name").not_to exist
      end
    end

    context "with removed packages" do
      let(:tap_changes) { "D\tFormula/old-formula.rb\nD\tCasks/old-cask.rb\n" }

      def cached_descriptions(type) = CacheStoreDatabase.use(type) { |db| db.select { true } }

      before do
        CacheStoreDatabase.use(:descriptions) do |db|
          db.set("foo/bar/old-formula", "Old formula")
          db.set("kept-formula", "Kept formula")
        end
        CacheStoreDatabase.use(:cask_descriptions) do |db|
          db.set("foo/bar/old-cask", ["Old cask", nil])
          db.set("kept-cask", ["Kept cask", nil])
        end
      end

      it "removes them from the description caches", :aggregate_failures do
        expect { described_class.new(["--quiet"]).run }
          .to output("Updated 1 tap (foo/bar).\n").to_stderr_from_any_process
        expect([cached_descriptions(:descriptions), cached_descriptions(:cask_descriptions)])
          .to eq([{ "kept-formula" => "Kept formula" }, { "kept-cask" => ["Kept cask", nil] }])
      end
    end
  end

  it "explains the move to InfluxDB to users who disabled analytics before it" do
    allow(Utils::Analytics).to receive_messages(messages_displayed?: false, no_message_output?: false,
                                                disabled?: true, influx_message_displayed?: false)
    allow(Homebrew::Settings).to receive(:read).and_return("true")

    expect { described_class.new([]).initial_messages }.to output(<<~EOS).to_stdout
      ==> Analytics have moved to Homebrew's InfluxDB instance in the EU.
      Homebrew collects less data than before and has deleted all Google Analytics data.
        https://docs.brew.sh/Analytics
      To help Homebrew's volunteer maintainers, consider re-enabling analytics:
        brew analytics on
    EOS
  end

  it "warns about obsolete analytics settings even in quiet mode" do
    ENV["HOMEBREW_NO_GOOGLE_ANALYTICS"] = "1"
    expect { described_class.new(["--quiet"]).initial_messages }
      .to output(/HOMEBREW_NO_GOOGLE_ANALYTICS has no effect/).to_stderr
  end

  context "when checking whether the core taps are needed" do
    let(:core_tap) { CoreTap.instance }
    let(:cask_tap) { CoreCaskTap.instance }

    def stub_installed_tap(tap, branch:, last_commit_date:)
      git_repository = instance_double(GitRepository, last_commit_date: last_commit_date.to_s)
      allow(tap).to receive_messages(installed?: true, git_branch: branch, git_repository:)
    end

    before do
      # `brew tests` and CI set these, which all skip the check.
      %w[
        HOMEBREW_DEVELOPER HOMEBREW_DEV_CMD_RUN HOMEBREW_GITHUB_HOSTED_RUNNER GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED
      ].each { |variable| ENV.delete(variable) }
      ENV["HOMEBREW_UPDATE_BEFORE"] = ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
      # Stops the report once the core taps have been checked.
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      allow(Homebrew::API).to receive(:write_names_and_aliases)
    end

    it "untaps those whose default branch was last updated a month ago", :aggregate_failures do
      stub_installed_tap(core_tap, branch: "main", last_commit_date: Date.today.prev_month)
      allow(cask_tap).to receive(:installed?).and_return(false)
      expect(core_tap).to receive(:uninstall)
      expect(cask_tap).not_to receive(:uninstall)

      expect { described_class.new(["--quiet"]).run }
        .to output("==> homebrew/core is old and unneeded, untapping to save space...\n").to_stderr_from_any_process
    end

    it "suggests untapping those that may still be in use", :aggregate_failures do
      stub_installed_tap(core_tap, branch: "my-work", last_commit_date: Date.today.prev_month)
      stub_installed_tap(cask_tap, branch: "main", last_commit_date: Date.today)
      expect(core_tap).not_to receive(:uninstall)
      expect(cask_tap).not_to receive(:uninstall)

      expect { described_class.new(["--quiet"]).run }.to output(<<~EOS).to_stderr_from_any_process
        Installing from the API is now the default behaviour.
        You can save space and time by running:
          brew untap homebrew/core
          brew untap homebrew/cask
      EOS
    end

    it "taps homebrew/core as unchanged when not installing from the API", :aggregate_failures do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      revision = "c" * 40
      allow(core_tap).to receive_messages(installed?: false, git_head: revision)
      expect(core_tap).to receive(:ensure_installed!)

      described_class.new(["--quiet"]).run

      expect([ENV.fetch("HOMEBREW_UPDATE_BEFORE_HOMEBREW_HOMEBREW_CORE", nil),
              ENV.fetch("HOMEBREW_UPDATE_AFTER_HOMEBREW_HOMEBREW_CORE", nil)]).to eq([revision, revision])
    end
  end

  it "fails when completions, manpages and docs cannot be linked", :aggregate_failures do
    ENV["HOMEBREW_UPDATE_BEFORE"] = ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_TEST"] = "1"
    ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
    allow(Tap).to receive(:installed).and_return([])
    allow(Homebrew::Reinstall).to receive(:reinstall_pkgconf_if_needed!)
    allow(Utils::Link).to receive(:link_completions).and_raise("link failure")

    expect { described_class.new(["--quiet"]).run }
      .to output("Error: Failed to link all completions, docs and manpages:\n  link failure\n")
      .to_stderr_from_any_process
    expect(Homebrew).to have_failed
  end
end
