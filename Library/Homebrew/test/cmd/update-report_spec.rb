# typed: true
# frozen_string_literal: true

require "cmd/update-report"
require "formula_versions"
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

  it "copies update revisions once for duplicate redirect records", :aggregate_failures do
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("/tmp/homebrew-foo\thttps://github.com/new/homebrew-foo.git\n" * 2)

    tap = instance_double(Tap, repository_var_suffix: "_OLD_HOMEBREW_FOO")
    allow(Tap).to receive(:from_path).with("/tmp/homebrew-foo").and_return(tap)
    expect(tap).to receive(:apply_redirected_remote!).once
                                                     .with("https://github.com/new/homebrew-foo.git", quiet: true) do
      allow(tap).to receive(:repository_var_suffix).and_return("_NEW_HOMEBREW_FOO")
    end
    update_report = described_class.new(["--quiet"])

    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE_OLD_HOMEBREW_FOO"] = "123"
    ENV["HOMEBREW_UPDATE_AFTER_OLD_HOMEBREW_FOO"] = "456"

    update_report.apply_redirected_remotes

    expect(ENV.fetch("HOMEBREW_UPDATE_BEFORE_NEW_HOMEBREW_FOO")).to eq("123")
    expect(ENV.fetch("HOMEBREW_UPDATE_AFTER_NEW_HOMEBREW_FOO")).to eq("456")
  end

  it "refuses an off-allowlist redirect and rolls the tap back to its pre-update revision", :aggregate_failures do
    tap, before_revision, branch = setup_redirected_tap("foo")
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://attacker.example/homebrew-foo\n")
    allow(Homebrew::EnvConfig).to receive_messages(allowed_taps: "https://allowed.example/homebrew-foo",
                                                   disable_load_formula?: true, no_install_from_api?: true)
    update_report = described_class.new(["--quiet"])

    with_env(
      "HOMEBREW_REDIRECTED_REMOTES_FILE"                   => redirected_remotes_file.to_s,
      "HOMEBREW_UPDATE_BEFORE"                             => "a" * 40,
      "HOMEBREW_UPDATE_AFTER"                              => "a" * 40,
      "HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}" => before_revision,
    ) do
      expect { update_report.run }.to raise_error(SystemExit)
    end

    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp).to eq(before_revision)
    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/remotes/origin/#{branch}").chomp)
      .to eq(before_revision)
    expect(Utils.popen_read("git", "-C", tap.path, "config", "remote.origin.url").chomp)
      .to eq("https://allowed.example/homebrew-foo")
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "preserves local changes when rolling back a denied redirect", :aggregate_failures do
    tap, before_revision, = setup_redirected_tap("dirty")
    (tap.path/"before").write("local edit")
    (tap.path/"notes").write("untracked")
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://github.com/Homebrew/homebrew-dirty\n")
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)

    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision

    expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)

    expect([(tap.path/"before").read, (tap.path/"notes").read]).to eq(["local edit", "untracked"])
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "leaves receipts on the old tap when a renaming redirect is denied and rolled back", :aggregate_failures do
    tap, before_revision, = setup_redirected_tap("receipts")
    tabfile = HOMEBREW_CELLAR/"redirected-formula/1.0/INSTALL_RECEIPT.json"
    tabfile.dirname.mkpath
    tab = Tab.empty
    tab.tabfile = tabfile
    tab.tap = tap
    tab.write
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://github.com/newowner/homebrew-receipts\n")
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)

    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision

    expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)

    expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("allowed/receipts")
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "rolls back the updated branch without rewinding a developer branch", :aggregate_failures do
    tap, before_revision, branch = setup_redirected_tap("branch")
    system "git", "-C", tap.path.to_s, "checkout", "-q", "-b", "my-work", before_revision
    (tap.path/"work").write("developer commit")
    system "git", "-C", tap.path.to_s, "add", "work"
    system "git", "-C", tap.path.to_s, "commit", "-q", "-m", "work"
    work_revision = Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://github.com/Homebrew/homebrew-branch\n")
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)
    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
    ENV["HOMEBREW_UPDATE_BRANCH#{tap.repository_var_suffix}"] = branch

    expect { described_class.new(["--quiet"]).run }.to raise_error(SystemExit)
    expect(["HEAD", "refs/heads/#{branch}", "refs/remotes/origin/#{branch}"].map do |ref|
      Utils.popen_read("git", "-C", tap.path, "rev-parse", ref).chomp
    end).to eq([work_revision, before_revision, before_revision])
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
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

    context "when running the report" do
      include_context "when running the report"

      it "warns about Homebrew/brew after the report and before the auto-update's blank line", :aggregate_failures do
        allow(Utils).to receive(:popen_read).and_return("1.0.0\n")
        ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
        ENV["HOMEBREW_UPDATE_AFTER"] = "d" * 40
        update_report = described_class.new(["--auto-update"])
        allow(update_report).to receive(:puts)

        expect(update_report).to receive(:puts).with(/^No changes to formulae/).ordered
        expect(update_report).to receive(:warn_if_branch_not_updated)
          .with("Homebrew/brew", an_instance_of(GitRepository), "d" * 40)
          .ordered
        expect(update_report).to receive(:puts).with(no_args).ordered

        update_report.run
      end

      it "warns about a tap even when nothing was reported as updated", :aggregate_failures do
        system "git", "-C", tap.path.to_s, "checkout", "-q", "-b", "my-work", before_revision
        system "git", "-C", tap.path.to_s, "remote", "remove", "origin"
        ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
        ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
        ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
        ENV["HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"] = updated_revision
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
          Reset taps to point to the correct remote branches by running `brew tap --repair`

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
    end
  end

  it "rolls back a denied redirect after a conflicted stash pop", :aggregate_failures do
    tap, before_revision, branch = setup_redirected_tap("conflict")
    (tap.path/"before").write("local edit")
    system "git", "-C", tap.path.to_s, "stash", "push", "-q"
    (tap.path/"before").write("upstream edit")
    system "git", "-C", tap.path.to_s, "commit", "-q", "-am", "upstream"
    system "git", "-C", tap.path.to_s, "update-ref", "refs/remotes/origin/#{branch}", "HEAD"
    system "git", "-C", tap.path.to_s, "stash", "pop", "-q"
    user_stash = Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/stash").chomp
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://github.com/Homebrew/homebrew-conflict\n")
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)
    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"] = before_revision
    ENV["HOMEBREW_UPDATE_BRANCH#{tap.repository_var_suffix}"] = branch

    update_report = described_class.new(["--quiet"])
    expect(update_report).to receive(:odie).with(satisfy do |message|
      rollback_stash = Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/stash").chomp
      message.include?(user_stash) && message.include?(rollback_stash)
    end).and_raise(SystemExit)
    expect { update_report.run }.to raise_error(SystemExit)
    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp).to eq(before_revision)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "continues rolling back other taps when one repository is locked", :aggregate_failures do
    locked_tap, locked_before, = setup_redirected_tap("locked")
    clean_tap, clean_before, = setup_redirected_tap("clean")
    (locked_tap.path/".git/index.lock").write("")
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write(
      "#{locked_tap.path}\thttps://github.com/Homebrew/homebrew-locked\n" \
      "#{clean_tap.path}\thttps://github.com/Homebrew/homebrew-clean\n",
    )
    allow(Homebrew::EnvConfig).to receive_messages(disable_load_formula?: true, no_install_from_api?: true)
    ENV["HOMEBREW_REDIRECTED_REMOTES_FILE"] = redirected_remotes_file.to_s
    ENV["HOMEBREW_UPDATE_BEFORE"] = "a" * 40
    ENV["HOMEBREW_UPDATE_AFTER"] = "a" * 40
    ENV["HOMEBREW_UPDATE_BEFORE#{locked_tap.repository_var_suffix}"] = locked_before
    ENV["HOMEBREW_UPDATE_BEFORE#{clean_tap.repository_var_suffix}"] = clean_before

    update_report = described_class.new(["--quiet"])
    expect(update_report).to receive(:odie).with(
      a_string_including(locked_before, "git -C #{locked_tap.path.to_s.shellescape} reset --hard #{locked_before}"),
    ).and_raise(SystemExit)
    expect { update_report.run }.to raise_error(SystemExit)
    expect(Utils.popen_read("git", "-C", clean_tap.path, "rev-parse", "HEAD").chomp).to eq(clean_before)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "rolls back every denied tap when several off-allowlist redirects are in the file", :aggregate_failures do
    foo_tap, foo_before, foo_branch = setup_redirected_tap("foo")
    bar_tap, bar_before, bar_branch = setup_redirected_tap("bar")
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write(
      "#{foo_tap.path}\thttps://attacker.example/homebrew-foo\n" \
      "#{bar_tap.path}\thttps://attacker.example/homebrew-bar\n",
    )
    allow(Homebrew::EnvConfig).to receive_messages(
      allowed_taps:          "https://allowed.example/homebrew-foo https://allowed.example/homebrew-bar",
      disable_load_formula?: true,
      no_install_from_api?:  true,
    )
    update_report = described_class.new(["--quiet"])

    with_env(
      "HOMEBREW_REDIRECTED_REMOTES_FILE"                       => redirected_remotes_file.to_s,
      "HOMEBREW_UPDATE_BEFORE"                                 => "a" * 40,
      "HOMEBREW_UPDATE_AFTER"                                  => "a" * 40,
      "HOMEBREW_UPDATE_BEFORE#{foo_tap.repository_var_suffix}" => foo_before,
      "HOMEBREW_UPDATE_BEFORE#{bar_tap.repository_var_suffix}" => bar_before,
    ) do
      expect { update_report.run }.to raise_error(SystemExit)
    end

    expect(Utils.popen_read("git", "-C", foo_tap.path, "rev-parse", "HEAD").chomp).to eq(foo_before)
    expect(Utils.popen_read("git", "-C", foo_tap.path, "rev-parse", "refs/remotes/origin/#{foo_branch}").chomp)
      .to eq(foo_before)
    expect(Utils.popen_read("git", "-C", bar_tap.path, "rev-parse", "HEAD").chomp).to eq(bar_before)
    expect(Utils.popen_read("git", "-C", bar_tap.path, "rev-parse", "refs/remotes/origin/#{bar_branch}").chomp)
      .to eq(bar_before)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "rolls back the remote-tracking ref for a denied redirect when HEAD is detached", :aggregate_failures do
    tap, before_revision, branch = setup_redirected_tap("foo")
    # Detached HEAD makes `symbolic-ref HEAD` empty, so the rollback must fall back to origin/HEAD.
    system "git", "-C", tap.path.to_s, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/#{branch}"
    system "git", "-C", tap.path.to_s, "checkout", "-q", "--detach", "HEAD"
    redirected_remotes_file = mktmpdir/"redirected-remotes"
    redirected_remotes_file.write("#{tap.path}\thttps://attacker.example/homebrew-foo\n")
    allow(Homebrew::EnvConfig).to receive_messages(allowed_taps: "https://allowed.example/homebrew-foo",
                                                   disable_load_formula?: true, no_install_from_api?: true)
    update_report = described_class.new(["--quiet"])

    with_env(
      "HOMEBREW_REDIRECTED_REMOTES_FILE"                   => redirected_remotes_file.to_s,
      "HOMEBREW_UPDATE_BEFORE"                             => "a" * 40,
      "HOMEBREW_UPDATE_AFTER"                              => "a" * 40,
      "HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}" => before_revision,
    ) do
      expect { update_report.run }.to raise_error(SystemExit)
    end

    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "HEAD").chomp).to eq(before_revision)
    expect(Utils.popen_read("git", "-C", tap.path, "rev-parse", "refs/remotes/origin/#{branch}").chomp)
      .to eq(before_revision)
  ensure
    FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"allowed"
  end

  it "migrates supported Caskroom Ruby and internal JSON metadata to JSON for all users" do
    caskroom = mktmpdir/"Caskroom"
    rb_caskfile = caskroom/"local-caffeine/.metadata/1.0/20250101000000.000/Casks/local-caffeine.rb"
    json_caskfile = rb_caskfile.sub_ext(".json")
    uninstall_flight_caskfile =
      caskroom/"with-uninstall-preflight/.metadata/1.0/20250101000000.000/Casks/with-uninstall-preflight.rb"
    receiptless_caskfile =
      caskroom/"receiptless-cask/.metadata/1.0/20250101000000.000/Casks/receiptless-cask.rb"
    receiptless_json_caskfile = receiptless_caskfile.sub_ext(".json")
    internal_json_caskfile = caskroom/"api-cask/.metadata/1.0/20250101000000.000/Casks/api-cask.internal.json"
    api_caskfile = internal_json_caskfile.dirname/"api-cask.json"
    rb_caskfile.dirname.mkpath
    rb_caskfile.write <<~RUBY
      cask "local-caffeine" do
        version "1.0"
        sha256 :no_check
        url "https://example.com/local-caffeine.zip"
        name "Local Caffeine"
        homepage "https://example.com/local-caffeine"
        app "Caffeine.app"
      end
    RUBY
    uninstall_flight_caskfile.dirname.mkpath
    uninstall_flight_caskfile.write <<~RUBY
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
    receiptless_caskfile.dirname.mkpath
    receiptless_caskfile.write <<~RUBY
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
    internal_json_caskfile.dirname.mkpath
    internal_json_caskfile.write JSON.pretty_generate({
      "homepage"      => "https://example.com/api-cask",
      "names"         => ["API Cask"],
      "raw_artifacts" => [[":app", ["API Cask.app"]]],
      "sha256"        => "no_check",
      "url_args"      => ["https://example.com/api-cask.zip"],
      "version"       => "1.0",
    })
    (caskroom/"api-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
      "source"              => { "version" => "1.0" },
      "uninstall_artifacts" => [{ "app" => ["API Cask.app"] }],
    })

    allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
    allow(Homebrew::EnvConfig).to receive_messages(developer?: false, disable_load_formula?: true,
                                                   no_install_from_api?: true)

    run_quiet_update_report

    loaded_cask = Cask::CaskLoader.load_from_installed_caskfile(json_caskfile)
    loaded_receiptless_cask = Cask::CaskLoader.load_from_installed_caskfile(receiptless_json_caskfile)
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
      loaded_receiptless_cask.artifacts_list(uninstall_only: true),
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

  it "skips Cask metadata backups from interrupted upgrades", :aggregate_failures do
    caskroom = mktmpdir/"Caskroom"
    caskfile = caskroom/"example/.metadata/2.0/20250101000000.000/Casks/example.json"
    backup_caskfile = caskroom/"example/.metadata/1.0.upgrading/20240101000000.000/Casks/example.json"
    caskfile.dirname.mkpath
    caskfile.write('{"version":"2.0","name":"Example"}')
    backup_caskfile.dirname.mkpath
    backup_caskfile.write("{}")
    (caskroom/"example/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
      "source"              => { "version" => "2.0" },
      "uninstall_artifacts" => [{ "app" => ["Example.app"] }],
    })
    allow(Cask::Caskroom).to receive(:path).and_return(caskroom)

    expect do
      2.times { described_class.new([]).migrate_caskroom_caskfiles_to_json }
    end.not_to output.to_stderr
    expect([JSON.parse(caskfile.read), backup_caskfile.read]).to eq([{}, "{}"])
  end

  it "skips Cask metadata from older versions", :aggregate_failures do
    caskroom = mktmpdir/"Caskroom"
    caskfile = caskroom/"test-cask/.metadata/2.0/20250201000000.000/Casks/test-cask.rb"
    old_caskfile = caskroom/"test-cask/.metadata/1.0/20250101000000.000/Casks/test-cask.json"
    caskfile.dirname.mkpath
    caskfile.write <<~RUBY
      cask "test-cask" do
        version "2.0"
        app "Test.app"
      end
    RUBY
    old_caskfile.dirname.mkpath
    old_caskfile.write("{}")
    (caskroom/"test-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
      "source"              => { "version" => "2.0" },
      "uninstall_artifacts" => [{ "app" => ["Test.app"] }],
    })
    allow(Cask::Caskroom).to receive(:path).and_return(caskroom)

    expect { described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json }.not_to output.to_stderr
    expect([
      caskfile.exist?,
      JSON.parse(caskfile.sub_ext(".json").read),
      old_caskfile.read,
    ]).to eq([false, {}, "{}"])
  end

  it "migrates renamed Cask metadata without following old token symlinks", :aggregate_failures do
    caskroom = mktmpdir/"Caskroom"
    caskfile = caskroom/"new-cask/.metadata/2.0/20250101000000.000/Casks/new-cask.rb"
    caskfile.dirname.mkpath
    caskfile.write <<~RUBY
      cask "new-cask" do
        version "2.0"
        app "New.app"
      end
    RUBY
    (caskroom/"new-cask/.metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
      "source"              => { "version" => "2.0" },
      "uninstall_artifacts" => [{ "app" => ["New.app"] }],
    })
    FileUtils.ln_s "new-cask", caskroom/"old-cask"
    allow(Cask::Caskroom).to receive(:path).and_return(caskroom)

    expect { described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json }.not_to output.to_stderr
    expect([caskfile.exist?, JSON.parse(caskfile.sub_ext(".json").read)]).to eq([false, {}])
  end

  it "repairs migrated Cask metadata that differs" do
    caskroom = mktmpdir/"Caskroom"
    caskfile = caskroom/"mismatched/.metadata/1.0/20250101000000.000/Casks/mismatched.rb"
    json_caskfile = caskfile.sub_ext(".json")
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

  it "repairs existing JSON metadata once", :aggregate_failures do
    caskroom = mktmpdir/"Caskroom"
    caskfile = caskroom/"stubbed/.metadata/1.0/20250101000000.000/Casks/stubbed.json"
    caskfile.dirname.mkpath
    caskfile.write("{}")
    allow(Cask::Caskroom).to receive(:path).and_return(caskroom)
    allow(Homebrew::EnvConfig).to receive_messages(developer?: false, disable_load_formula?: true,
                                                   no_install_from_api?: true)
    allow(Cask::CaskLoader::FromNameLoader).to receive(:try_new).and_call_original
    expect(Cask::CaskLoader::FromNameLoader).to receive(:try_new).once.with("stubbed", warn: false).and_return(
      instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new("stubbed") { app "Stubbed.app" }),
    )

    2.times { run_quiet_update_report }
    expect(JSON.parse(caskfile.read)).to eq({
      "artifacts" => [{ "app" => ["Stubbed.app"] }],
    })
  end

  it "migrates the aged Caskroom fixture eras and preserves their artifacts", :aggregate_failures do
    # The fixture holds installed metadata byte-for-byte as older Homebrew versions wrote it.
    caskroom = Cask::Caskroom.path
    FileUtils.cp_r TEST_FIXTURE_DIR/"cask/aged_caskroom", caskroom
    pre_receipt_rb_caskfile = caskroom/"pre-receipt-rb/.metadata/1.0/20250101000000.000/Casks/pre-receipt-rb.rb"
    pre_receipt_rb_json_caskfile = pre_receipt_rb_caskfile.sub_ext(".json")
    pre_receipt_stubbed_caskfile =
      caskroom/"pre-receipt-stubbed/.metadata/1.0/20250101000000.000/Casks/pre-receipt-stubbed.json"
    receipt_era_stub_caskfile =
      caskroom/"receipt-era-stub/.metadata/1.0/20250101000000.000/Casks/receipt-era-stub.json"
    internal_json_caskfile =
      caskroom/"internal-json/.metadata/1.0/20250101000000.000/Casks/internal-json.internal.json"
    migrated_internal_caskfile = internal_json_caskfile.dirname/"internal-json.json"
    uninstall_flight_caskfile =
      caskroom/"uninstall-flight-block/.metadata/1.0/20250101000000.000/Casks/uninstall-flight-block.rb"
    pre_receipt_stubbed_cask = Cask::Cask.new("pre-receipt-stubbed") { app "Pre Receipt Stubbed.app" }
    allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
    expect(Cask::CaskLoader::FromAPILoader).to receive(:try_new).once.with("pre-receipt-stubbed").and_return(
      instance_double(Cask::CaskLoader::FromAPILoader, load: pre_receipt_stubbed_cask),
    )

    described_class.new(["--quiet"]).migrate_caskroom_caskfiles_to_json

    migrated_rb_cask = Cask::CaskLoader.load_from_installed_caskfile(pre_receipt_rb_json_caskfile)
    receipt_era_stub_cask = Cask::CaskLoader.load_from_installed_caskfile(receipt_era_stub_caskfile)
    migrated_internal_cask = Cask::CaskLoader.load_from_installed_caskfile(migrated_internal_caskfile)
    expect([
      pre_receipt_rb_caskfile.exist?,
      JSON.parse(pre_receipt_rb_json_caskfile.read),
      migrated_rb_cask.version.to_s,
      migrated_rb_cask.artifacts_list(uninstall_only: true),
      JSON.parse(pre_receipt_stubbed_caskfile.read),
      JSON.parse(receipt_era_stub_caskfile.read),
      receipt_era_stub_cask.artifacts_list(uninstall_only: true),
      internal_json_caskfile.exist?,
      JSON.parse(migrated_internal_caskfile.read),
      migrated_internal_cask.artifacts_list(uninstall_only: true),
      uninstall_flight_caskfile.exist?,
      uninstall_flight_caskfile.sub_ext(".json").exist?,
      Cask::CaskLoader.load_from_installed_caskfile(uninstall_flight_caskfile).uninstall_flight_blocks?,
    ]).to eq([
      false,
      { "artifacts" => [{ "app" => ["Pre Receipt Rb.app"] }] },
      "1.0",
      [{ app: ["Pre Receipt Rb.app"] }],
      { "artifacts" => [{ "app" => ["Pre Receipt Stubbed.app"] }] },
      {},
      [{ app: ["Receipt Era Stub.app"] }],
      false,
      {},
      [{ app: ["Internal JSON.app"] }],
      true,
      false,
      true,
    ])
  end

  describe Reporter do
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

    context "when updating a Tap other than the core Tap" do
      let(:tap) { Tap.fetch("foo", "bar") }

      before do
        (tap.path/"Formula").mkpath
      end

      after do
        FileUtils.rm_r(tap.path.parent)
      end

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

      specify "with formula migrated to cask in same tap" do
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

        # Verify the migration would be detected as formula-to-cask migration
        expect(tap).to have_attributes(
          tap_migrations: eq({ "old-formula" => "foo/bar/new-cask" }),
          cask_tokens:    include("new-cask"),
        )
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

    describe "#migrate_tap_migration" do
      include_context "with a migrating tap"

      before { allow(reporter).to receive(:system).and_return(true) }

      it "installs a formula's renamed cask by its full name" do
        (tap.path/"tap_migrations.json").write '{ "old-formula": "homebrew/cask/new-cask" }'
        (CoreCaskTap.instance.path/"Casks").mkpath
        (HOMEBREW_PREFIX/"Caskroom").mkpath
        (HOMEBREW_CELLAR/"old-formula/1.0").mkpath
        tab = Tab.empty
        tab.tabfile = HOMEBREW_CELLAR/"old-formula/1.0/INSTALL_RECEIPT.json"
        tab.tap = tap
        tab.write
        allow(reporter).to receive(:report).and_return({ D: [], DC: [], T: ["foo/bar/old-formula"] })

        expect(reporter).to receive(:system)
          .with(HOMEBREW_BREW_FILE.to_s, "install", "--cask", "homebrew/cask/new-cask")
        reporter.migrate_tap_migration
      end

      it "installs a cask's renamed formula by its full name" do
        (tap.path/"tap_migrations.json").write '{ "old-cask": "homebrew/core/new-formula" }'
        (HOMEBREW_PREFIX/"Caskroom/old-cask").mkpath
        stub_cask_migration_report

        expect(reporter).to receive(:system)
          .with(HOMEBREW_BREW_FILE.to_s, "install", "--overwrite", "homebrew/core/new-formula")
        reporter.migrate_tap_migration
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

      it "skips casks installed from a different tap", :aggregate_failures do
        tab = Cask::Tab.from_file(tabfile)
        tab.tap = "other/tap"
        tab.write

        expect(reporter).not_to receive(:system)
        reporter.migrate_tap_migration

        expect(JSON.parse(tabfile.read).dig("source", "tap")).to eq("other/tap")
      end

      it "skips untrusted cask targets", :aggregate_failures do
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "homebrew/cask/old-cask").and_return(false)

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

    describe "#migrate_tap_migration when a third-party cask is renamed" do
      include_context "with an installed cask migrating between taps"

      before do
        stub_cask_migration_report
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

      it "reports a failed token migration and continues with later migrations", :aggregate_failures do
        (new_tap.path/"Casks/another-cask.rb").write ""
        another_tabfile = HOMEBREW_PREFIX/"Caskroom/another-cask/.metadata/INSTALL_RECEIPT.json"
        another_tabfile.dirname.mkpath
        another_tabfile.write(tabfile.read)
        allow(tap).to receive(:tap_migrations)
          .and_return("old-cask" => migration_target, "another-cask" => new_tap.name)
        allow(reporter).to receive(:report)
          .and_return({ D: [], DC: ["foo/bar/old-cask", "foo/bar/another-cask"], T: [] })
        allow(Homebrew::Trust).to receive(:trusted?).with(:cask, "baz/qux/another-cask").and_return(true)
        allow(FileUtils).to receive(:cp_r).and_raise(Errno::EACCES)

        expect { reporter.migrate_tap_migration }.to output(/Permission denied/).to_stderr
        expect([
          JSON.parse(tabfile.read).dig("source", "tap"),
          JSON.parse(another_tabfile.read).dig("source", "tap"),
        ]).to eq(["foo/bar", "baz/qux"])
      end

      it "preserves a destination from another tap and recommends reinstalling", :aggregate_failures do
        destination_tabfile = HOMEBREW_PREFIX/"Caskroom/new-cask/.metadata/INSTALL_RECEIPT.json"
        destination_tabfile.dirname.mkpath
        destination_tab = Cask::Tab.empty
        destination_tab.tabfile = destination_tabfile
        destination_tab.tap = "other/tap"
        destination_tab.write
        destination_caskfile = destination_tabfile.dirname/"1.0/20250101000000.000/Casks/new-cask.json"
        destination_caskfile.dirname.mkpath
        destination_caskfile.write("{}")
        source_receipt = tabfile.read
        destination_receipt = destination_tabfile.read

        expect(Cask::Installer).not_to receive(:new)
        expect do
          reporter.migrate_tap_migration
          hub.migrate_cask_renames
        end.to output(%r{installed from another tap.*brew reinstall --cask baz/qux/new-cask}m).to_stderr
        expect([tabfile.read, destination_tabfile.read]).to eq([source_receipt, destination_receipt])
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
end
