# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/tap"

RSpec.describe Homebrew::Cmd::TapCmd do
  it_behaves_like "parseable arguments"

  it "taps a given Tap", :integration_test do
    path = setup_test_tap

    expect { brew "tap", "homebrew/bar", path/".git" }
      .to output(/Tapped/).to_stderr
      .and be_a_success
  end

  it "repairs every installed tap with --repair", :aggregate_failures do
    tap = Tap.fetch("homebrew", "foo")
    allow(Tap).to receive(:installed).and_return([tap])
    expect(tap).to receive(:link_completions_and_manpages)
    expect(tap).to receive(:fix_remote_configuration)

    described_class.new(["--repair"]).run
  end

  it "lists the installed taps sorted by name" do
    allow(Tap).to receive(:installed).and_return([Tap.fetch("homebrew", "foo"), Tap.fetch("homebrew", "bar")])

    expect { described_class.new([]).run }.to output("homebrew/bar\nhomebrew/foo\n").to_stdout
  end

  it "fails without a backtrace for an invalid tap name" do
    expect { described_class.new(["invalid"]).run }
      .to output("Error: Invalid tap name: 'invalid'\n").to_stderr
      .and raise_error(SystemExit)
  end

  it "does not fail when the tap is already tapped", :aggregate_failures do
    tap = Tap.fetch("homebrew", "foo")
    expect(tap).to receive(:install)
      .with(clone_target: nil, custom_remote: false, quiet: false, verify: true, force: false)
      .and_raise(TapAlreadyTappedError.new(tap.name))

    expect { described_class.new([tap.name]).run }.not_to output.to_stderr
  end
end
