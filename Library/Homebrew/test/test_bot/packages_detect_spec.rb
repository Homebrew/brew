# typed: strict
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::PackagesDetect do
  sig { returns(Pathname) }
  let(:path) { mktmpdir }

  describe "::DEFAULT_TEST_FORMULAE" do
    it "uses GitHub-hosted, dependency-free formulae for default formula testing" do
      expect(Homebrew::TestBot::PackagesDetect::DEFAULT_TEST_FORMULAE).to eq(%w[termbox bats-core])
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

      github_event(tap, "pull_request", "refs/pull/1/merge")
    end

    after do
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "reports changed formulae and casks with separate lists for additions and deletions", :aggregate_failures do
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
end
