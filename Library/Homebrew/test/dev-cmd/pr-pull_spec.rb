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

  describe "#run" do
    let(:third_party_tap) { Tap.fetch("someone", "foo") }

    after { FileUtils.rm_rf(third_party_tap.path.parent) }

    it "reports an invalid changed formula in a third-party tap" do
      third_party_formula = third_party_tap.formula_dir/"foo.rb"
      third_party_formula.dirname.mkpath
      third_party_formula.write(formula)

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

        allow(Homebrew::Trust).to receive(:trusted_tap?).with(third_party_tap).and_return(true)
        allow(Tap).to receive(:from_path).and_return(third_party_tap)
        allow(Utils::Git).to receive(:set_name_email!)
        allow(Utils::Git).to receive(:setup_gpg!)
        allow(GitHub).to receive_messages(pull_request_labels: [], issues: [], get_workflow_run: [],
                                          get_artifact_urls: [])
        ENV["GITHUB_SHA"] = original_hash

        expect do
          described_class.new([
            "1", "--tap=#{third_party_tap.name}", "--head-sha=#{third_party_tap.git_head}",
            "--no-commit", "--no-upload"
          ]).run
        end.to raise_error(TapFormulaUnreadableError, /no_autobump! can only be used in official Homebrew taps/)
      end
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

    it "squashes a formula or cask correctly", :aggregate_failures do
      secondary_author = "Someone Else <me@example.com>"
      (tap.path/"Formula").mkpath
      formula_file.write(formula)
      cd tap.path do
        SystemCommand.safe_system Utils::Git.git, "init"
        SystemCommand.safe_system Utils::Git.git, "add", formula_file
        SystemCommand.safe_system Utils::Git.git, "commit", "-m", "foo 1.0 (new formula)"
        original_hash = Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp
        File.write(formula_file, formula_revision)
        SystemCommand.safe_system Utils::Git.git, "commit", formula_file, "-m", "revision"
        File.write(formula_file, formula_version)
        SystemCommand.safe_system Utils::Git.git, "commit", formula_file, "-m", "version",
                                  "--author=#{secondary_author}"
        pr_pull.autosquash!(original_hash, tap:)
        expect(tap.git_repository.commit_message).to include("foo 2.0")
        expect(tap.git_repository.commit_message).to include("Co-authored-by: #{secondary_author}")
      end

      (path/"Casks").mkpath
      cask_file.write(cask)
      cd path do
        SystemCommand.safe_system Utils::Git.git, "add", cask_file
        SystemCommand.safe_system Utils::Git.git, "commit", "-m", "food 1.0 (new cask)"
        original_hash = Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp
        File.write(cask_file, cask_rebuild)
        SystemCommand.safe_system Utils::Git.git, "commit", cask_file, "-m", "rebuild"
        File.write(cask_file, cask_version)
        SystemCommand.safe_system Utils::Git.git, "commit", cask_file, "-m", "version", "--author=#{secondary_author}"
        pr_pull.autosquash!(original_hash, tap:)
        git_repo = GitRepository.new(path)
        expect(git_repo.commit_message).to include("food 2.0")
        expect(git_repo.commit_message).to include("Co-authored-by: #{secondary_author}")
      end
    end

    context "when squashing raises an error" do
      let!(:original_hash) do
        (tap.path/"Formula").mkpath
        formula_file.write(formula)
        cd(tap.path) do
          SystemCommand.safe_system Utils::Git.git, "init"
          SystemCommand.safe_system Utils::Git.git, "add", formula_file
          SystemCommand.safe_system Utils::Git.git, "commit", "-m", "foo 1.0 (new formula)"
          Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp
        end
      end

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
    it "signs off a formula or cask", :aggregate_failures do
      (tap.path/"Formula").mkpath
      formula_file.write(formula)
      cd tap.path do
        SystemCommand.safe_system Utils::Git.git, "init"
        SystemCommand.safe_system Utils::Git.git, "add", formula_file
        SystemCommand.safe_system Utils::Git.git, "commit", "-m", "foo 1.0 (new formula)"
      end
      pr_pull.signoff!(tap.git_repository)
      expect(tap.git_repository.commit_message).to include("Signed-off-by:")

      (path/"Casks").mkpath
      cask_file.write(cask)
      cd path do
        SystemCommand.safe_system Utils::Git.git, "add", cask_file
        SystemCommand.safe_system Utils::Git.git, "commit", "-m", "food 1.0 (new cask)"
      end
      pr_pull.signoff!(tap.git_repository)
      expect(tap.git_repository.commit_message).to include("Signed-off-by:")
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
