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

  it "shows the Git log for a given Formula and Cask", :aggregate_failures, :cask, :integration_test do
    setup_test_formula "testball"

    core_tap = CoreTap.instance
    commit_tap(core_tap, "Testball")

    shallow_tap = Tap.fetch("homebrew", "shallow")

    system "git", "clone", "--depth=1", "file://#{core_tap.path}", shallow_tap.path.to_s

    expect { brew "log", "#{shallow_tap}/testball" }
      .to output(/This is a test commit for Testball/).to_stdout
      .and output(%r{Warning: homebrew/shallow is a shallow clone}).to_stderr
      .and be_a_success

    expect(shallow_tap.path/".git/shallow").to exist, "A shallow clone should have been created."

    commit_tap(CoreCaskTap.instance, "local-caffeine")
    expect { brew "log", "--cask", "local-caffeine" }
      .to output(/This is a test commit for local-caffeine/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end
end
