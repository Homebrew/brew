# typed: strict
# frozen_string_literal: true

require "cmd/log"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Log do
  it_behaves_like "parseable arguments"

  sig { params(tap: Tap, name: String).void }
  def commit_tap(tap, name)
    tap.path.cd do
      system "git", "init"
      system "git", "add", "--all"
      system "git", "commit", "-m", "This is a test commit for #{name}"
    end
  end

  context "with a shallow formula tap" do
    sig { returns(Tap) }
    let(:shallow_tap) { Tap.fetch("homebrew", "shallow") }

    before do
      setup_test_formula "testball"
      core_tap = CoreTap.instance
      commit_tap(core_tap, "Testball")
      system "git", "clone", "--depth=1", "file://#{core_tap.path}", shallow_tap.path.to_s
      commit_tap(CoreCaskTap.instance, "local-caffeine")
    end

    sig { params(args: String, message: String, warning: T.nilable(Regexp)).void }
    def expect_log(*args, message:, warning: nil)
      stderr = warning ? output(warning) : not_to_output
      expect { brew "log", *args }
        .to output(/This is a test commit for #{message}/).to_stdout.and stderr.to_stderr.and be_a_success
    end

    it "shows the Git log for a Formula and Cask", :aggregate_failures, :cask, :integration_test do
      expect_log("#{shallow_tap}/testball", message: "Testball",
                                            warning: %r{Warning: homebrew/shallow is a shallow clone})
      expect(shallow_tap.path/".git/shallow").to exist, "A shallow clone should have been created."
      expect_log("--cask", "local-caffeine", message: "local-caffeine")
    end
  end

  context "with a formula file in a shallow repository outside a tap" do
    sig { returns(Pathname) }
    let(:repository) { mktmpdir }

    before do
      FileUtils.touch repository/"foo.rb"
      git = ["git", "-C", repository.to_s]
      system(*git, "init", "--quiet")
      system(*git, "add", "--all")
      system(*git, "commit", "--quiet", "--message", "Add foo")
      (repository/".git/shallow").write Utils.popen_read(*git, "rev-parse", "HEAD")
    end

    it "suggests unshallowing that repository" do
      expect { described_class.new(["--oneline", (repository/"foo.rb").to_s]).run }
        .to output(/git -C "#{Regexp.escape(repository.to_s)}" fetch --unshallow/).to_stderr
        .and output(/Add foo/).to_stdout_from_any_process
    end
  end
end
