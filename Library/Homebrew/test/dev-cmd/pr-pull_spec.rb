# typed: true
# frozen_string_literal: true

require "system_command"

require "dev-cmd/pr-pull"
require "utils/git"
require "tap"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::DevCmd::PrPull do
  subject(:pr_pull) { described_class.new(["foo"]) }

  let(:formula_revision) do
    <<~RUBY
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"
        revision 1
      end
    RUBY
  end
  let(:formula) do
    <<~RUBY
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tgz"
      end
    RUBY
  end
  let(:cask) do
    <<~RUBY
      cask "food" do
        version "1.0"
        sha256 "a"
        url "https://brew.sh/food-\#{version}.tgz"
      end
    RUBY
  end

  def formula_version
    <<~RUBY
      class Foo < Formula
        url "https://brew.sh/foo-2.0.tgz"
      end
    RUBY
  end

  def cask_version
    <<~RUBY
      cask "food" do
        version "2.0"
        sha256 "a"
        url "https://brew.sh/food-\#{version}.tgz"
      end
    RUBY
  end

  def tap = Tap.fetch("Homebrew", "foo")
  def formula_file = tap.path/"Formula/foo.rb"
  def cask_file = tap.cask_dir/"food.rb"
  def path = Pathname(HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo")

  def git(*args)
    Utils.safe_popen_read("git", "-C", tap.path, args:).chomp
  end

  def init_tap(files)
    formula_file.dirname.mkpath
    git("init", "-q", "-b", "main")
    commit("base", files.merge(formula_file => formula))
  end

  def commit(message, files)
    files.each { |file, contents| contents ? file.write(contents) : file.unlink }
    git("add", "-A")
    git("commit", "-qm", message)
  end

  include FileUtils

  it_behaves_like "parseable arguments"

  it "loads the cask loader itself" do
    script = 'require "global"; require "dev-cmd/pr-pull"; print Cask::CaskLoader.name'
    expect(Utils.popen_read(RUBY_PATH, "-I", HOMEBREW_LIBRARY_PATH.to_s, "-e", script, err: :out))
      .to eq("Cask::CaskLoader")
  end

  describe "#check_pull_request_head_sha!" do
    it "outputs the pull request head SHA" do
      allow(GitHub).to receive(:pull_request_commits).with("Homebrew", "foo", "1").and_return(["actual"])

      expect do
        described_class.new(["1"]).check_pull_request_head_sha!("Homebrew", "foo", "1")
      end.to output(/Pull request #1 head SHA: actual/).to_stdout
    end
  end

  describe "#pull_request!" do
    it "rejects an invalid URL before changing the tap" do
      expect { pr_pull.pull_request!("not-a-url", tap) }.to raise_error(SystemExit)
    end
  end

  describe "#download_artifacts!" do
    it "skips missing workflows only when requested" do
      cmd = described_class.new(["--no-upload", "--ignore-missing-artifacts=tests.yml", "1"])
      allow(GitHub).to receive(:get_workflow_run)
        .and_return([[], "Homebrew", "foo", "1", "tests.yml", GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES, "bottles{,_*}"])
      expect(GitHub).not_to receive(:get_artifact_urls)

      cmd.download_artifacts!("Homebrew", "foo", "1", head_sha: "abc")
    end
  end

  describe "#run" do
    let(:third_party_tap) { Tap.fetch("someone", "foo") }

    after { FileUtils.rm_rf(third_party_tap.path.parent) }

    context "with a trusted third-party tap" do
      before do
        allow(Homebrew::Trust).to receive(:trusted_tap?).with(third_party_tap).and_return(true)
        allow(Tap).to receive(:from_path).and_return(third_party_tap)
        allow(Utils::Git).to receive(:set_name_email!)
        allow(Utils::Git).to receive(:setup_gpg!)
        allow(GitHub).to receive_messages(pull_request_labels: [], issues: [], get_workflow_run: [],
                                          get_artifact_urls: [])

        third_party_formula = write_test_file(third_party_tap.formula_dir/"foo.rb", formula)
        cd third_party_tap.path do
          SystemCommand.safe_system Utils::Git.git, "init"
          SystemCommand.safe_system Utils::Git.git, "add", third_party_formula
          SystemCommand.safe_system Utils::Git.git, "commit", "-m", "foo 1.0 (new formula)"
          original_hash = Utils.safe_popen_read("git", "rev-parse", "HEAD").chomp
          third_party_formula.write <<~RUBY
            class Foo < Formula
              url "https://brew.sh/foo-2.0.tgz"
              no_autobump! because: "some reason"
            end
          RUBY
          SystemCommand.safe_system Utils::Git.git, "commit", third_party_formula, "-m", "foo 2.0"
          Formulary.clear_cache

          ENV["GITHUB_SHA"] = original_hash
        end
      end

      it "reports an invalid changed formula in a third-party tap" do
        cd third_party_tap.path do
          expect do
            described_class.new([
              "1", "--tap=#{third_party_tap.name}", "--head-sha=#{third_party_tap.git_head}",
              "--no-commit", "--no-upload"
            ]).run
          end.to raise_error(TapFormulaUnreadableError, /no_autobump! can only be used in official Homebrew taps/)
        end
      end

      it "gives autosquash the commit that the pull request was replayed onto" do
        command = described_class.new(["1", "--tap=#{third_party_tap.name}", "--head-sha=#{"a" * 40}",
                                       "--autosquash", "--no-upload"])
        allow(command).to receive_messages(cherry_pick_pr!: nil, signoff!: nil, formulae_need_bottles?: false)
        expect(command).to receive(:autosquash!)
          .with(ENV.fetch("GITHUB_SHA"), hash_including(replayed_onto: third_party_tap.git_repository.head_ref))

        cd(third_party_tap.path) { command.run }
      end

      def retained_bottle_path(needs_bottles:)
        ENV["GITHUB_ACTIONS"] = "true"
        (output = mktmpdir/"output").write("")
        ENV["GITHUB_OUTPUT"] = output.to_s
        command = described_class.new(["1", "--tap=#{third_party_tap.name}", "--head-sha=#{"a" * 40}",
                                       "--no-commit", "--no-upload", "--retain-bottle-dir"])
        allow(command).to receive(:formulae_need_bottles?).and_return(needs_bottles)
        allow(GitHub).to receive_messages(get_artifact_urls: ["https://example.com/bottles.zip"])
        allow(GitHub).to receive(:download_artifact) { FileUtils.touch "foo--2.0.arm64_tahoe.bottle.json" }
        cd(third_party_tap.path) { command.run }
        output.read[/^bottle_path=(.*)$/, 1]
      end

      it "names the directory of the bottles that it retains" do
        expect(Pathname(retained_bottle_path(needs_bottles: true))/"foo--2.0.arm64_tahoe.bottle.json").to exist
      end

      it "names no bottle directory when the pull request needs no bottles" do
        expect(retained_bottle_path(needs_bottles: false)).to be_nil
      end
    end
  end

  describe "#pull_request! when cherry-picking" do
    subject(:pr_pull) { described_class.new(["--branch-okay", "--clean", "1"]) }

    def widget_file = tap.path/"Formula/widget.rb"

    def install_block
      <<~RUBY
        def install
          system "./configure"
          system "make"
          system "make", "install"
          man1.install "widget.1"
        end
      RUBY
    end

    def livecheck_block
      <<~RUBY
        livecheck do
          url "https://brew.sh/widget"
          regex(/widget-v?([0-9.]+)/i)
        end
      RUBY
    end

    def widget(version, *blocks)
      <<~RUBY
        class Widget < Formula
          url "https://brew.sh/widget-#{version}.tgz"
          sha256 "#{"0" * 64}"

        #{blocks.join("\n")}
          test do
            system bin/"widget"
          end
        end
      RUBY
    end

    before do
      ENV.delete("GITHUB_SHA")
      allow(GitHub).to receive_messages(pull_request_labels: ["CI-no-bottles"], issues: [])
      allow(SystemCommand).to receive(:run).and_call_original
      init_tap(widget_file => widget("1.0", install_block, livecheck_block), tap.path/"README.md" => "original")
      git("remote", "add", "origin", ".")
      commit("widget 1.1", widget_file => widget("1.1", livecheck_block, install_block))
      git("switch", "-qc", "pr", "HEAD^")
    end

    def cherry_pick
      allow(GitHub).to receive(:pull_request_commits)
        .and_return(git("rev-list", "--reverse", "main..pr").lines(chomp: true))
      git("switch", "-q", "main")
      pr_pull.pull_request!("1", tap)
    end

    def expect_rejected_pick(message)
      original = git("rev-parse", "main")
      (tap.path/"README.md").write("local edit")
      expect { cherry_pick }.to raise_error(SystemExit).and output(message).to_stderr
      expect(git("rev-parse", "HEAD")).to eq(original)
      expect((tap.path/"README.md").read).to eq("local edit")
    end

    def merge_args
      ["-C", tap.path, "merge-tree", "--write-tree", git("rev-parse", "main"), git("rev-parse", "pr")]
    end

    it "restores the target when replay rolls back an unrelated bump", :aggregate_failures do
      commit("foo 2.0", formula_file => formula_version, widget_file => widget("1.1", livecheck_block, install_block))
      commit("undo widget", widget_file => widget("1.0", install_block, livecheck_block))
      expect_rejected_pick(/does not match/)
    end

    it "restores the target when replay inserts a second install method", :aggregate_failures do
      commit("simplify install", widget_file => widget("1.0", "def install\n  system 'make'\nend\n", livecheck_block))
      commit("foo 2.0", formula_file => formula_version, widget_file => widget("1.0", livecheck_block))
      commit("restore install", widget_file => widget("1.0", install_block, livecheck_block))
      expect_rejected_pick(/does not match/)
    end

    it "checks and accepts a multi-commit bump on a moved target", :aggregate_failures do
      commit("revision", formula_file => formula_revision)
      commit("foo 2.0", formula_file => formula_version)
      expect(SystemCommand).to receive(:run).with("git", args: merge_args).and_call_original
      cherry_pick
      expect(git("rev-parse", "HEAD^{tree}")).to eq(git("merge-tree", "--write-tree", "HEAD~2", "pr"))
    end

    it "restores the target when the head conflicts despite a clean replay", :aggregate_failures do
      commit("foo 2.0", formula_file => formula_version, widget_file => widget("1.1", livecheck_block, install_block))
      commit("widget 1.2", widget_file => widget("1.2", livecheck_block, install_block))
      expect_rejected_pick(/conflict/)
    end

    it "restores the target when Git cannot write a merge tree", :aggregate_failures do
      commit("foo 2.0", formula_file => formula_version)
      allow(SystemCommand).to receive(:run).with("git", args: merge_args)
                                           .and_return(instance_double(SystemCommand::Result, exit_status: 129))
      expect_rejected_pick(/Git 2\.38/)
    end
  end

  describe "#autosquash!" do
    let(:cask_rebuild) do
      <<~RUBY
        cask "food" do
          desc "Helpful description"
          version "1.0"
          sha256 "a"
          url "https://brew.sh/food-\#{version}.tgz"
        end
      RUBY
    end

    def initial_commit(file, contents, message)
      file.dirname.mkpath
      file.write(contents)
      cd tap.path do
        SystemCommand.safe_system Utils::Git.git, "init"
        SystemCommand.safe_system Utils::Git.git, "add", file
        SystemCommand.safe_system Utils::Git.git, "commit", "-m", message
        Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp
      end
    end

    def squash_changes(file, original_hash, change, message, version)
      cd tap.path do
        File.write(file, change)
        SystemCommand.safe_system Utils::Git.git, "commit", file, "-m", message
        File.write(file, version)
        SystemCommand.safe_system Utils::Git.git, "commit", file, "-m", "version", "--author=#{secondary_author}"
        pr_pull.autosquash!(original_hash, tap:)
      end
    end

    def secondary_author = "Someone Else <me@example.com>"

    it "squashes a formula revision and version bump" do
      original_hash = initial_commit(formula_file, formula, "foo 1.0 (new formula)")
      squash_changes(formula_file, original_hash, formula_revision, "revision", formula_version)
      expect(tap.git_repository.commit_message).to include("foo 2.0", "Co-authored-by: #{secondary_author}")
    end

    it "squashes a cask rebuild and version bump" do
      original_hash = initial_commit(cask_file, cask, "food 1.0 (new cask)")
      squash_changes(cask_file, original_hash, cask_rebuild, "rebuild", cask_version)
      expect(GitRepository.new(path).commit_message).to include("food 2.0", "Co-authored-by: #{secondary_author}")
    end

    context "with a series that cannot be squashed" do
      def bar_file = tap.path/"Formula/bar.rb"
      def demo_file = tap.path/"Formula/demo.rb"
      def demo_formula = formula.sub("Foo", "Demo")
      def bar_revision = formula_revision.sub("Foo", "Bar")

      before do
        init_tap(bar_file => formula.sub("Foo", "Bar"), demo_file => demo_formula)
        git("branch", "base")
      end

      def expect_rejected_series(message)
        head = git("rev-parse", "HEAD")
        expect(Formulary).not_to receive(:from_contents)
        expect { pr_pull.autosquash!("base", tap:) }.to raise_error(SystemExit).and output(message).to_stderr
        expect(git("rev-parse", "HEAD")).to eq(head)
        expect(git("status", "--porcelain")).to be_empty
      end

      it "rejects a two-file commit grouped with an earlier bump before loading formulae", :aggregate_failures do
        commit("foo 2.0", formula_file => formula_version)
        commit("revise bar", formula_file => "#{formula_version}# temporary\n", bar_file => bar_revision)
        commit("tidy foo", formula_file => formula_version)
        commit("bar 2.0", bar_file => formula_version.sub("Foo", "Bar"))
        expect_rejected_series(/exactly one file/)
      end

      it "counts a file replaced by a symlink before loading formulae", :aggregate_failures do
        ln_sf formula_revision.sub("Foo", "Demo"), demo_file
        commit("foo 2.0", formula_file => formula_version)
        commit("delete demo", demo_file => nil)
        commit("restore demo", demo_file => demo_formula)
        expect_rejected_series(/exactly one file/)
      end

      it "restores the target and keeps local edits when it rejects a replayed series", :aggregate_failures do
        commit("two files", formula_file => formula_version, bar_file => bar_revision)
        demo_file.write("local edit")
        expect { pr_pull.autosquash!("base", tap:, replayed_onto: "base") }
          .to raise_error(SystemExit).and output(/exactly one file/).to_stderr
        expect([git("rev-parse", "HEAD"), demo_file.read]).to eq([git("rev-parse", "base"), "local edit"])
      end

      it "keeps commits made before the replay when it rejects a replayed series", :aggregate_failures do
        commit("foo 2.0", formula_file => formula_version)
        commit("two files", formula_file => formula, bar_file => bar_revision)
        expect { pr_pull.autosquash!("base", tap:, replayed_onto: "HEAD~") }
          .to raise_error(SystemExit).and output(/exactly one file/).to_stderr
        expect(git("log", "-1", "--format=%s")).to eq("foo 2.0")
      end

      it "rejects a merge before loading a formula from a discarded side branch", :aggregate_failures do
        commit("add hidden", tap.path/"Formula/hidden.rb" => formula.sub("Foo", "Hidden"))
        git("switch", "-qc", "pr", "base")
        commit("foo 2.0", formula_file => formula_version)
        git("merge", "--strategy=ours", "-m", "merge", "main")
        expect_rejected_series(/merge commit/)
      end
    end

    context "when squashing raises an error" do
      let!(:original_hash) { initial_commit(formula_file, formula, "foo 1.0 (new formula)") }

      before do
        cd tap.path do
          File.write(formula_file, formula_revision)
          SystemCommand.safe_system Utils::Git.git, "commit", formula_file, "-m", "revision"
        end
        allow(Utils::Git).to receive(:cherry_pick!).and_raise(
          ErrorDuringExecution.new(["git", "cherry-pick"], status: 1),
        )
      end

      it "aborts the cherry-pick when cherry_picked is true", :aggregate_failures do
        cd(tap.path) do
          allow(pr_pull).to receive(:system).and_call_original
          expect(pr_pull).to receive(:system).with("git", "-C", tap.path.to_s, "cherry-pick", "--abort")
          expect do
            pr_pull.autosquash!(original_hash, tap:, cherry_picked: true)
          end.to raise_error(ErrorDuringExecution)
        end
      end

      it "does not abort the cherry-pick when cherry_picked is false", :aggregate_failures do
        cd(tap.path) do
          allow(pr_pull).to receive(:system).and_call_original
          expect(pr_pull).not_to receive(:system).with("git", "-C", tap.path.to_s, "cherry-pick", "--abort")
          expect do
            pr_pull.autosquash!(original_hash, tap:, cherry_picked: false)
          end.to raise_error(ErrorDuringExecution)
        end
      end
    end
  end

  describe "#signoff!" do
    context "with a formula in the tap" do
      before do
        (tap.path/"Formula").mkpath
        formula_file.write(formula)

        cd(tap.path) { SystemCommand.safe_system Utils::Git.git, "init" }
      end

      def commit_and_sign(file, message)
        cd tap.path do
          SystemCommand.safe_system Utils::Git.git, "add", file
          SystemCommand.safe_system Utils::Git.git, "commit", "-m", message
        end
        pr_pull.signoff!(tap.git_repository)
      end

      it "signs off a formula" do
        commit_and_sign(formula_file, "foo 1.0 (new formula)")
        expect(tap.git_repository.commit_message).to include("Signed-off-by:")
      end

      it "signs off a cask" do
        (path/"Casks").mkpath
        cask_file.write(cask)
        commit_and_sign(cask_file, "food 1.0 (new cask)")
        expect(tap.git_repository.commit_message).to include("Signed-off-by:")
      end
    end
  end

  describe "#get_package" do
    it "returns a formula" do
      expect(pr_pull.get_package(tap, "foo", formula_file, formula)).to be_a(Formula)
    end

    it "returns nil for an unknown formula" do
      expect(pr_pull.get_package(tap, "foo", formula_file, "")).to be_nil
    end

    it "returns a cask" do
      expect(pr_pull.get_package(tap, "foo", cask_file, cask)).to be_a(Cask::Cask)
    end

    it "returns nil for an unknown cask" do
      expect(pr_pull.get_package(tap, "foo", cask_file, "")).to be_nil
    end

    context "with a third-party tap", :trust_store do
      def tap = Tap.fetch("someone", "foo")

      it "refuses an untrusted cask before evaluating its source" do
        expect { pr_pull.get_package(tap, "food", cask_file, 'raise "cask evaluated"') }
          .to raise_error(Homebrew::UntrustedTapError, %r{someone/foo/food})
      end

      it "loads the cask when the tap is trusted" do
        Homebrew::Trust.trust!(:tap, tap)

        expect(pr_pull.get_package(tap, "food", cask_file, cask)).to be_a(Cask::Cask)
      end

      it "loads the cask when only the cask is trusted" do
        Homebrew::Trust.trust!(:cask, "someone/foo/food")

        expect(pr_pull.get_package(tap, "food", cask_file, cask)).to be_a(Cask::Cask)
      end

      it "loads the cask when tap trust is not required" do
        allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(true)

        expect(pr_pull.get_package(tap, "food", cask_file, cask)).to be_a(Cask::Cask)
      end
    end
  end

  describe "#determine_bump_subject" do
    it "correctly bumps a new formula" do
      expect(pr_pull.determine_bump_subject("", formula, formula_file)).to eq("foo 1.0 (new formula)")
    end

    it "correctly bumps a new cask" do
      expect(pr_pull.determine_bump_subject("", cask, cask_file)).to eq("food 1.0 (new cask)")
    end

    it "correctly bumps a formula version" do
      expect(pr_pull.determine_bump_subject(formula, formula_version, formula_file)).to eq("foo 2.0")
    end

    it "correctly bumps a cask version" do
      expect(pr_pull.determine_bump_subject(cask, cask_version, cask_file)).to eq("food 2.0")
    end

    it "correctly bumps a cask checksum" do
      cask_checksum = <<~RUBY
        cask "food" do
          desc "Helpful description"
          version "1.0"
          sha256 "b"
          url "https://brew.sh/food-\#{version}.tgz"
        end
      RUBY
      expect(pr_pull.determine_bump_subject(cask, cask_checksum, cask_file)).to eq("food: checksum update")
    end

    it "correctly bumps a formula revision with reason" do
      expect(pr_pull.determine_bump_subject(
               formula, formula_revision, formula_file, reason: "for fun"
             )).to eq("foo: revision for fun")
    end

    it "correctly bumps a formula rebuild" do
      formula_rebuild = <<~RUBY
        class Foo < Formula
          desc "Helpful description"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY
      expect(pr_pull.determine_bump_subject(formula, formula_rebuild, formula_file)).to eq("foo: rebuild")
    end

    it "correctly bumps a formula deletion" do
      expect(pr_pull.determine_bump_subject(formula, "", formula_file)).to eq("foo: delete")
    end

    it "correctly bumps a cask deletion" do
      expect(pr_pull.determine_bump_subject(cask, "", cask_file)).to eq("food: delete")
    end
  end
end
