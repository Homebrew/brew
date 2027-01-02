# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::PackagesDetect do
  sig { returns(Pathname) }
  let(:path) { mktmpdir }

  describe "::DEFAULT_TEST_FORMULAE" do
    it "uses GitHub-hosted, dependency-free formulae for default formula testing" do
      expect(Homebrew::TestBot::PackagesDetect::DEFAULT_TEST_FORMULAE).to eq(%w[termbox bats-core chibi-scheme])
    end
  end

  sig { returns(Homebrew::Cmd::TestBotCmd::Args) }
  def args = Homebrew::Cmd::TestBotCmd.new(["--only-packages-detect"]).args

  sig { params(tap: Tap, message: String, initial: T::Boolean, empty: T::Boolean).void }
  def commit_tap(tap, message, initial: false, empty: false)
    git = ["git", "-C", tap.path.to_s]
    Utils.safe_popen_read(*git, "init", "-b", "main") if initial
    Utils.safe_popen_read(*git, "add", "-A")
    Utils.safe_popen_read(*git, "commit", *("--allow-empty" if empty), "-m", message)
  end

  sig { params(tap: Tap, event: String, ref: String).void }
  def github_event(tap, event, ref)
    if event == "pull_request"
      ENV.update("GITHUB_BASE_REF" => "main", "GITHUB_ACTIONS" => "true")
    else
      ENV.delete("GITHUB_BASE_REF")
    end
    ENV["GITHUB_REPOSITORY"] = tap.full_name
    ENV["GITHUB_EVENT_NAME"] = event
    ENV["GITHUB_REF"] = ref
    ENV["GITHUB_SHA"] = Utils.safe_popen_read("git", "-C", tap.path.to_s, "rev-parse", "HEAD").chomp
    ENV["GITHUB_OUTPUT"] = (tap.path/"output").to_s
  end

  it "identifies an unknown CI provider" do
    ENV.update("CI" => "1", "GITHUB_ACTIONS" => nil, "GITHUB_SHA" => nil)
    mktmpdir.cd do
      expect { Homebrew::TestBot::TestRunner.run!(nil, git: "git", args:) }
        .to output(/Unknown CI provider/).to_stderr
    end
  end

  context "with formula and cask changes in a pull request" do
    sig { returns(Tap) }
    let(:tap) { Tap.fetch("thirdparty/mixed") }

    before do
      removed = write_test_file(tap.cask_dir/"removed.rb", "# removed")
      app = write_test_file(tap.cask_dir/"a/app.rb", "# first")
      git = ["git", "-C", tap.path.to_s]
      commit_tap(tap, "Initial tap", initial: true)
      Utils.safe_popen_read(*git, "remote", "add", "origin", tap.path.to_s)
      Utils.safe_popen_read(*git, "switch", "-c", "changes")
      removed.unlink
      app.append_lines("# changed")
      (tap.cask_dir/"new.rb").write("# new")
      write_test_file(tap.path/"Formula/new.rb", "# formula")
      commit_tap(tap, "Change both packages")
    end

    after do
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "reports changed formulae and casks with separate lists for additions and deletions", :aggregate_failures do
      github_event(tap, "pull_request", "refs/pull/1/merge")

      mktmpdir.cd do
        expect { expect(Homebrew::TestBot::TestRunner.run!(tap, git: "git", args:)).to be(true) }
          .to output(%r{deleted_casks +thirdparty/mixed/removed}).to_stdout
      end

      expect((tap.path/"output").readlines(chomp: true)).to include(*%w[
        testing_formulae=thirdparty/mixed/new
        testing_casks=thirdparty/mixed/new,thirdparty/mixed/app
        added_casks=thirdparty/mixed/new
        deleted_casks=thirdparty/mixed/removed
      ])
    end
  end

  describe "::changed_packages" do
    sig { returns(Tap) }
    let(:tap) { Tap.fetch("thirdparty/names") }

    before do
      allow(tap).to receive(:path).and_return(path)
      commit_tap(tap, "Initial tap", initial: true, empty: true)
    end

    it "treats Ruby to JSONC conversions as modifications and ignores tap metadata" do
      file = write_test_file(path/"Casks/app.rb", "# cask")
      commit_tap(tap, "Add cask")
      file.rename(file.sub_ext(".jsonc").to_s)
      write_test_file(path/"formula_renames.json", "{}")
      commit_tap(tap, "Convert cask")

      allow(CoreCaskTap.instance).to receive(:path).and_return(path)
      expect(described_class.changed_packages(CoreCaskTap.instance, "HEAD~..HEAD", check_cask_paths: true))
        .to eq(cask: [[], ["app"], []], formula: [[], [], []])
    end

    context "with JSONC changes" do
      before do
        file = write_test_file(path/"Formula/f/foo.rb", "# formula")
        removed = write_test_file(path/"Casks/removed.jsonc", "{}")
        commit_tap(tap, "Add packages")
        file.rename(file.sub_ext(".jsonc").to_s)
        removed.unlink
        write_test_file(path/"Formula/bar.jsonc", "{}")
        write_test_file(path/"Casks/app.jsonc", "{}")
        write_test_file(path/"Formula/release.json", "{}")
        commit_tap(tap, "Update packages")
      end

      it "detects changes only for the matching official tap", :aggregate_failures do
        allow(CoreTap.instance).to receive(:path).and_return(path)
        allow(CoreCaskTap.instance).to receive(:path).and_return(path)
        expect(described_class.changed_packages(CoreTap.instance, "HEAD~..HEAD"))
          .to eq(formula: [["bar"], ["foo"], []], cask: [[], [], []])
        expect(described_class.changed_packages(CoreCaskTap.instance, "HEAD~..HEAD").fetch(:cask))
          .to eq([["app"], [], ["removed"]])
        expect(described_class.changed_packages(tap, "HEAD~..HEAD"))
          .to eq(formula: [[], [], ["thirdparty/names/foo"]], cask: [[], [], []])
      end
    end

    it "rejects file names containing control characters" do
      write_test_file(tap.cask_dir/"app\nother.rb", "# cask")
      commit_tap(tap, "Add a cask")

      expect { described_class.changed_packages(tap, "HEAD~..HEAD") }.to raise_error(/Invalid file name/)
    end

    test_each(%w[Casks Formula]) do |directory|
      it "rejects package names containing a comma in #{directory}" do
        write_test_file(path/directory/"foo,bar.rb", "# package")
        commit_tap(tap, "Add a package")

        expect { described_class.changed_packages(tap, "HEAD~..HEAD") }.to raise_error(/Invalid package name/)
      end
    end

    it "allows deleting a package with a comma in its name" do
      write_test_file(path/"Casks/foo,bar.rb", "# package")
      commit_tap(tap, "Add a package")
      (path/"Casks/foo,bar.rb").unlink
      commit_tap(tap, "Delete a package")

      expect(described_class.changed_packages(tap, "HEAD~..HEAD")).to include(cask: [[], [], [/foo,bar\z/]])
    end

    it "ignores Ruby files that are neither formulae nor casks" do
      write_test_file(path/"Formula/foo.rb", "# formula")
      write_test_file(path/"cmd/brew-foo.rb", "# command")
      commit_tap(tap, "Add a formula and a command")

      expect(described_class.changed_packages(tap, "HEAD~..HEAD"))
        .to eq({ formula: [["thirdparty/names/foo"], [], []], cask: [[], [], []] })
    end

    it "escapes misplaced file names in annotations" do
      write_test_file(path/"app,other.rb", "# misplaced")
      commit_tap(tap, "Add a misplaced cask")

      expect { described_class.changed_packages(tap, "HEAD~..HEAD", check_cask_paths: true) }
        .to raise_error(/wrong directory/).and output(/^::error file=app%2Cother\.rb::/).to_stdout
    end
  end

  context "when origin/HEAD is missing" do
    sig { returns(Tap) }
    subject(:test_tap) { Tap.fetch("thirdparty/queued") }

    sig { returns(T::Array[String]) }
    let(:git) { ["git", "-C", path.to_s] }

    before do
      allow(test_tap).to receive(:path).and_return(path)
      git
      commit_tap(test_tap, "Initial tap", initial: true, empty: true)
      Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/main", "HEAD")
      test_tap.cask_dir.mkpath
      (test_tap.cask_dir/"queued.rb").write("# new cask")
      commit_tap(test_tap, "Add queued cask")

      github_event(test_tap, "merge_group", "refs/heads/gh-readonly-queue/main/pr-1")
    end

    it "detects merge-group changes from origin/main", :aggregate_failures do
      detect = described_class.new("HEAD", tap: test_tap, git: "git", dry_run: false, fail_fast: false,
                                           verbose: false)

      detect.run!(args:)
      expect(detect.testing_casks).to eq(["thirdparty/queued/queued"])

      Utils.safe_popen_read(*git, "update-ref", "-d", "refs/remotes/origin/main")
      expect { detect.run!(args:) }.to raise_error(UsageError, %r{origin/main})
    end
  end

  it "accepts --only-formulae-detect as an alias for package detection" do
    expect(Homebrew::Cmd::TestBotCmd.new(["--only-formulae-detect"]).args.only_packages_detect?).to be(true)
  end

  it "requires a tap to detect changed casks" do
    detect = described_class.new("HEAD", tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)

    expect { detect.run!(args: Homebrew::Cmd::TestBotCmd.new(["--only-casks"]).args) }
      .to raise_error(UsageError, /specify a cask or a tap/)
  end

  context "with an explicit added cask in a local tap without an origin" do
    sig { returns(Tap) }
    subject(:local_tap) { Tap.fetch("thirdparty/local") }

    sig { returns(Homebrew::TestBot::Casks) }
    let(:casks) { instance_double(Homebrew::TestBot::Casks, failed_steps: [], ignored_steps: []) }

    before do
      %w[CI GITHUB_ACTIONS GITHUB_REPOSITORY].each { |key| ENV.delete(key) }
      allow(local_tap).to receive(:path).and_return(path)
      local_tap.cask_dir.mkpath
      (local_tap.cask_dir/"app.rb").write("# new cask")
      commit_tap(local_tap, "Add a cask", initial: true)
      allow(Homebrew::TestBot::Casks).to receive(:new).and_return(casks)
    end

    it "keeps Git and positional selection",
       :aggregate_failures do
      args = Homebrew::Cmd::TestBotCmd.new(%w[--only-casks --added-casks=other HEAD other]).args
      expect(casks).to receive(:run!).with(["thirdparty/local/app"],
                                           added_casks: contain_exactly("thirdparty/local/app", "other"), args:)
      expect(casks).to receive(:run!).with(["thirdparty/local/other"], added_casks: ["other"], args:)
      path.cd { Homebrew::TestBot::TestRunner.run!(local_tap, git: "git", args:) }
    end
  end

  it "uses the current commit for both endpoints without a tap or CI" do
    ENV.update("CI" => nil, "GITHUB_ACTIONS" => nil, "GITHUB_REPOSITORY" => nil)
    detect = described_class.new("HEAD", tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)
    allow(detect).to receive(:current_sha1).and_return("abc")
    expect(detect.revision_range).to eq([nil, "origin/HEAD", "abc", "abc"])
  end

  it "explains which GitHub Actions variables are missing" do
    ENV["GITHUB_ACTIONS"] = "true"
    %w[GITHUB_REPOSITORY GITHUB_SHA GITHUB_REF].each { |key| ENV.delete(key) }
    detect = described_class.new("HEAD", tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)

    expect { detect.revision_range }.to raise_error(SystemExit).and output(
      a_string_including("variables: GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_REF\n",
                         "docker run --env GITHUB_REPOSITORY --env GITHUB_SHA --env GITHUB_REF\n"),
    ).to_stderr
  end

  context "with a push to a branch of a third-party tap" do
    sig { returns(Tap) }
    let(:tap) { Tap.fetch("thirdparty/pushed") }

    before do
      tap.path.mkpath
      commit_tap(tap, "Initial tap", initial: true, empty: true)
      github_event(tap, "push", "refs/heads/main")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "fetches the branch and uses the pushed commit for both endpoints", :aggregate_failures do
      detect = described_class.new("HEAD", tap:, git: "git", dry_run: true, fail_fast: false, verbose: false)
      pushed_sha = ENV.fetch("GITHUB_SHA")

      expect(detect.revision_range).to eq([nil, "origin/main", pushed_sha, pushed_sha])
      expect(detect.steps.map(&:command))
        .to eq([["git", "-C", tap.path.to_s, "fetch", "origin", "+refs/heads/main"]])
    end
  end

  context "with an explicit core formula" do
    sig { params(options: String).returns(T::Array[String]) }
    def testing_formulae(*options)
      detect = described_class.new("testball", tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)
      detect.run!(args: Homebrew::Cmd::TestBotCmd.new(options).args)
      detect.testing_formulae
    end

    before do
      ENV.delete("GITHUB_ACTIONS")
      allow(CoreTap.instance).to receive(:ensure_installed!)
      write_test_file(CoreTap.instance.path/"Formula/testball.rb", <<~RUBY)
        class Testball < Formula
          url "https://brew.sh/testball-1.0.tar.gz"
        end
      RUBY
    end

    it "tests that formula from an installed core tap", :aggregate_failures do
      expect(CoreTap.instance).to receive(:ensure_installed!)
      expect(testing_formulae("--only-formulae")).to eq(["testball"])
    end

    it "also tests the default formulae when requested" do
      expect(testing_formulae("--test-default-formula")).to eq(%w[testball termbox bats-core chibi-scheme])
    end
  end

  context "with a core tap checkout that tracks an origin" do
    sig { returns(Homebrew::TestBot::PackagesDetect) }
    subject(:detect) do
      described_class.new("HEAD", tap: CoreTap.instance, git: "git", dry_run: true, fail_fast: false, verbose: false)
    end

    sig { returns(T::Array[String]) }
    def git = ["git", "-C", CoreTap.instance.path.to_s]

    sig { params(name: String, version: String, desc: String).void }
    def write_formula(name, version: "1.0", desc: "Test formula")
      write_test_file(CoreTap.instance.path/"Formula/#{name}.rb", <<~RUBY)
        class #{Formulary.class_s(name)} < Formula
          desc "#{desc}"
          url "https://brew.sh/#{name}-#{version}.tar.gz"
        end
      RUBY
    end

    # Commits the modified formulae to `origin/HEAD`, then changes them and adds the added formulae.
    sig { params(added: T::Array[String], modified: T::Array[String]).void }
    def change_formulae(added: [], modified: [])
      modified.each { |name| write_formula(name) }
      commit_tap(CoreTap.instance, "Initial tap", initial: true, empty: true)
      Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/main", "HEAD")
      Utils.safe_popen_read(*git, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
      return if added.empty? && modified.empty?

      added.each { |name| write_formula(name) }
      modified.each { |name| write_formula(name, version: "2.0") }
      commit_tap(CoreTap.instance, "Change formulae")
    end

    sig { params(options: String).returns(T::Array[String]) }
    def testing_formulae(*options)
      detect.run!(args: Homebrew::Cmd::TestBotCmd.new(options).args)
      detect.testing_formulae
    end

    before do
      %w[CI GITHUB_ACTIONS GITHUB_REPOSITORY GITHUB_SHA GITHUB_REF GITHUB_EVENT_NAME].each { |key| ENV.delete(key) }
    end

    it "compares the checkout with origin/HEAD" do
      change_formulae(added: ["foo"])
      origin_sha, head_sha = %w[origin/HEAD HEAD].map { |ref| Utils.safe_popen_read(*git, "rev-parse", ref).chomp }

      expect(detect.revision_range).to eq([nil, "origin/HEAD", origin_sha, head_sha])
    end

    it "prints the origin revision on a dry run" do
      change_formulae(added: ["foo"])

      expect { detect.run!(args: Homebrew::Cmd::TestBotCmd.new(["--dry-run"]).args) }
        .to output(%r{^ +tap origin/HEAD \h+ \(Initial tap\)$}).to_stdout
    end

    it "replaces Portable Ruby formulae with the default formulae when testing those" do
      change_formulae(added: %w[portable-ruby foo], modified: %w[portable-zlib bar])

      expect(testing_formulae("--test-default-formula")).to eq(%w[foo bar termbox bats-core chibi-scheme])
    end

    it "tests added Portable Ruby formulae as portable-ruby" do
      change_formulae(added: %w[portable-ruby portable-zlib])

      expect(testing_formulae).to eq(["portable-ruby"])
    end

    it "tests modified Portable Ruby formulae as portable-ruby" do
      change_formulae(modified: %w[portable-ruby portable-zlib])

      expect(testing_formulae).to eq(["portable-ruby"])
    end

    it "refuses to test Portable Ruby formulae together with other modified formulae" do
      change_formulae(modified: %w[portable-ruby foo])

      expect { testing_formulae }.to raise_error(SystemExit)
        .and output(/Portable Ruby \(and related formulae\) cannot be tested in the same job/).to_stderr
    end

    it "fails when there are no formulae or commits to test" do
      change_formulae

      expect { testing_formulae }.to raise_error(UsageError, /Did not find any formulae or commits to test!/)
    end

    sig { returns(T::Array[String]) }
    def merge_group_output
      github_event(CoreTap.instance, "merge_group", "refs/heads/gh-readonly-queue/main/pr-1")
      github_output = mktmpdir/"output"
      ENV.update("GITHUB_ACTIONS" => "true", "GITHUB_OUTPUT" => github_output.to_s,
                 "HOMEBREW_NO_INSTALL_FROM_API" => "1", "HOMEBREW_DISABLE_LOAD_FORMULA" => "1")
      detect.run!(args:)
      github_output.readlines(chomp: true)
    end

    it "only fetches formulae whose version or bottles changed in a merge group" do
      write_formula("steadyball")
      change_formulae(added: ["newball"], modified: ["bumpedball"])
      write_formula("steadyball", desc: "Changed description")
      commit_tap(CoreTap.instance, "Describe steadyball")

      expect(merge_group_output).to include("formulae_to_fetch=newball,bumpedball")
    end

    it "compares a JSONC conversion with its original Ruby path in a merge group" do
      write_formula("convertedball")
      change_formulae
      (CoreTap.instance.path/"Formula/convertedball.rb").unlink
      write_test_file(CoreTap.instance.path/"Formula/convertedball.jsonc", <<~JSON)
        {
          "version": "1.0", "url": "https://brew.sh/convertedball-1.0.tar.gz",
          "sha256": "#{"a" * 64}", "install": ["configure", "make install"],
        }
      JSON
      commit_tap(CoreTap.instance, "Convert a formula to JSONC")

      expect(merge_group_output).to include("testing_formulae=convertedball", "formulae_to_fetch=")
    end

    it "fetches a formula that repairs malformed JSONC in the base revision" do
      path = write_test_file(CoreTap.instance.path/"Formula/brokenball.jsonc", "{")
      change_formulae
      path.write JSON.generate(version: "1.0", url: "https://brew.sh/brokenball.tar.gz",
                               sha256: "a" * 64, install: ["go build"])
      commit_tap(CoreTap.instance, "Repair JSONC")

      expect(merge_group_output).to include("formulae_to_fetch=brokenball")
    end

    it "keeps the formula in the fetch list when loading the historical definition raises an argument error" do
      change_formulae(modified: ["bumpedball"])
      allow(detect).to receive(:formula_at_revision).and_raise(ArgumentError, "Invalid historical definition")

      expect(merge_group_output).to include("formulae_to_fetch=bumpedball")
    end

    it "reports an unreadable current definition instead of treating it as a historical failure" do
      write_formula("brokenball")
      change_formulae
      (CoreTap.instance.path/"Formula/brokenball.rb").unlink
      write_test_file(CoreTap.instance.path/"Formula/brokenball.jsonc", "{")
      commit_tap(CoreTap.instance, "Break JSONC")

      expect { merge_group_output }.to raise_error(TapFormulaUnreadableError, /brokenball/)
    end

    it "fetches when Prism cannot compare the previous version in a merge group" do
      write_test_file(CoreTap.instance.path/"Formula/complexball.rb", <<~RUBY)
        class Complexball < Formula
          url "https://brew.sh/complexball-1.0.tar.gz".freeze
        end
      RUBY
      change_formulae
      write_formula("complexball")
      commit_tap(CoreTap.instance, "Simplify the source URL")

      expect(merge_group_output).to include("formulae_to_fetch=complexball")
    end
  end
end
