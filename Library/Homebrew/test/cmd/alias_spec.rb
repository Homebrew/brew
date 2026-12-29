# typed: strict
# frozen_string_literal: true

require "cmd/alias"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Alias do
  it_behaves_like "parseable arguments"

  it "sets an alias", :aggregate_failures, :integration_test do
    expect { brew "alias", "foo-test=bar" }
      .to not_to_output.to_stdout
      .and not_to_output.to_stderr
      .and be_a_success

    alias_file = HOMEBREW_ALIASES/"foo_test"
    expect([alias_file.read.include?("brew bar $*"), (HOMEBREW_PREFIX/"bin/brew-foo-test").realpath])
      .to eq([true, alias_file])
  end

  describe "#run" do
    before { (HOMEBREW_PREFIX/"bin").mkpath }

    context "with existing aliases" do
      before do
        described_class.new(["foo=bar"]).run
        described_class.new(["shout=!echo"]).run
      end

      it "shows them all without arguments" do
        expect { described_class.new([]).run }
          .to output(a_string_including("brew alias foo='bar'\n", "brew alias shout='!echo'\n")).to_stdout
      end

      it "shows only the named alias" do
        expect { described_class.new(["shout"]).run }.to output("brew alias shout='!echo'\n").to_stdout
      end
    end

    it "opens the alias directory in an editor with --edit" do
      expect(Utils::Editor).to receive(:open).with(HOMEBREW_ALIASES.to_s)

      described_class.new(["--edit"]).run
    end

    it "opens a template for a new alias in an editor with --edit", :aggregate_failures do
      expect(Utils::Editor).to receive(:open).with((HOMEBREW_ALIASES/"foo").to_s)

      described_class.new(["--edit", "foo"]).run

      expect((HOMEBREW_ALIASES/"foo").read).to include("# alias: brew foo\n")
    end
  end
end
