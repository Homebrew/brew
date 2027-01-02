# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/update-test"

RSpec.describe Homebrew::DevCmd::UpdateTest do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "update-test"

  describe "#run" do
    sig { returns(Pathname) }
    let(:working_directory) { mktmpdir.realpath }

    sig { params(args: String, output: String).void }
    def stub_git_output(*args, output:)
      allow(Utils).to receive(:popen_read).with("git", *args).and_return(output)
    end

    sig { params(args: String).void }
    def run_update_test(*args)
      working_directory.cd { described_class.new(args).run }
    end

    before do
      allow(SystemCommand).to receive(:safe_system)
      allow(SystemCommand).to receive(:quiet_system).and_return(true)
      stub_git_output("merge-base", "origin/main", "HEAD", output: "merge-base-sha\n")
      stub_git_output("rev-parse", "merge-base-sha", output: "start-sha\n")
      stub_git_output("rev-parse", "HEAD", output: "end-sha\n")
      stub_git_output("branch", "--list", "main", output: "  main\n")
      stub_git_output("rev-parse", "main", output: "end-sha\n")
    end

    it "updates a clone from the merge base with origin/main to HEAD", :aggregate_failures do
      expect(SystemCommand).to receive(:safe_system).with("git", "checkout", "-B", "main", "end-sha").ordered
      expect(SystemCommand).to receive(:safe_system).with("git", "reset", "--hard", "start-sha").ordered
      expect(SystemCommand).to receive(:safe_system).with("brew", "update", "--verbose", "--debug").ordered

      expect { run_update_test }.to output(/^Start commit: start-sha\n  End commit: end-sha$/).to_stdout
    end

    it "runs the clone's `brew update` as a developer command against its own remote", :aggregate_failures do
      clone = working_directory/"update-test"
      expect(SystemCommand).to receive(:safe_system).with("brew", "update", "--verbose", "--debug") do
        expect(ENV.fetch("PATH")).to start_with("#{clone}/bin:")
        expect(ENV.to_h.slice("HOMEBREW_BREW_GIT_REMOTE", "HOMEBREW_DEV_CMD_RUN", "HOMEBREW_UPDATE_TO_TAG"))
          .to eq("HOMEBREW_BREW_GIT_REMOTE" => "#{clone}/remote.git", "HOMEBREW_DEV_CMD_RUN" => "1")
      end

      run_update_test
    end

    it "creates a main branch from origin/HEAD when the repository has none" do
      stub_git_output("branch", "--list", "main", output: "")
      expect(SystemCommand).to receive(:safe_system).with("git", "branch", "main", "origin/HEAD")

      run_update_test
    end

    it "starts from the commit passed to --commit" do
      stub_git_output("rev-parse", "v1.0", output: "tagged-sha\n")
      expect(SystemCommand).to receive(:safe_system).with("git", "reset", "--hard", "tagged-sha")

      run_update_test("--commit=v1.0")
    end

    it "starts from the last commit on origin/main before the date passed to --before" do
      stub_git_output("rev-list", "-n1", "--before=2020-01-01", "origin/main", output: "dated-sha\n")
      stub_git_output("rev-parse", "dated-sha", output: "dated-sha\n")
      expect(SystemCommand).to receive(:safe_system).with("git", "reset", "--hard", "dated-sha")

      run_update_test("--before=2020-01-01")
    end

    it "exits with an error when `brew update` leaves the branch on another commit" do
      stub_git_output("rev-parse", "main", output: "stale-sha\n")
      %w[start-sha end-sha stale-sha].each do |commit|
        stub_git_output("log", "-1", "--decorate", "--oneline", commit, output: "#{commit} (subject)\n")
      end

      expect { run_update_test }.to raise_error(SystemExit).and output(<<~EOS).to_stderr
        Error: `brew update` didn't update main!
        Start commit:        start-sha (subject)
        Expected end commit: end-sha (subject)
        Actual end commit:   stale-sha (subject)
      EOS
    end

    it "removes the clone afterwards" do
      run_update_test

      expect(working_directory/"update-test").not_to exist
    end

    it "keeps the clone with --keep-tmp" do
      run_update_test("--keep-tmp")

      expect(working_directory/"update-test").to exist
    end

    context "with --to-tag" do
      before do
        stub_git_output("tag", "--list", "--sort=-version:refname", output: "5.0.1\n5.0.0\n4.6.9\n")
        stub_git_output("rev-parse", "5.0.0^0", output: "previous-sha\n")
        stub_git_output("rev-parse", "5.0.1^0", output: "current-sha\n")
        stub_git_output("rev-parse", "stable", output: "current-sha\n")
      end

      it "updates a clone from the previous tag to the current tag", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system).with("git", "checkout", "-B", "main", "current-sha").ordered
        expect(SystemCommand).to receive(:safe_system).with("git", "reset", "--hard", "previous-sha").ordered
        expect(SystemCommand).to receive(:safe_system).with("brew", "update", "--verbose", "--debug").ordered do
          expect(ENV.fetch("HOMEBREW_UPDATE_TO_TAG", nil)).to eq("1")
        end

        run_update_test("--to-tag")
      end

      it "fetches tags for a shallow repository that has none" do
        FileUtils.touch (HOMEBREW_REPOSITORY/".git").tap(&:mkpath)/"shallow"
        allow(Utils).to receive(:popen_read).with("git", "tag", "--list", "--sort=-version:refname")
                                            .and_return("", "5.0.1\n5.0.0\n")
        expect(SystemCommand).to receive(:safe_system).with("git", "fetch", "--tags", "--depth=1")

        run_update_test("--to-tag")
      end

      it "exits with an error when there are no tags" do
        stub_git_output("tag", "--list", "--sort=-version:refname", output: "")

        expect { run_update_test("--to-tag") }
          .to raise_error(SystemExit).and output(/Could not find git tags!/).to_stderr
      end
    end
  end
end
