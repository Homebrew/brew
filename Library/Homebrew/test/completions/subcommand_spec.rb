# typed: strict
# frozen_string_literal: true

require "cmd/completions"

RSpec.describe Homebrew::Cmd::CompletionsCmd do
  before do
    Homebrew::Settings.clear_cache
    HOMEBREW_REPOSITORY.cd { system "git", "init", "--quiet" }
    allow(Tap).to receive(:installed).and_return([])
  end

  describe "state" do
    it "reports completions as not linked by default" do
      expect { described_class.new(["state"]).run }.to output("Completions are not linked.\n").to_stdout
    end

    it "reports completions as linked once they have been linked" do
      Homebrew::Settings.write(:linkcompletions, true)

      expect { described_class.new(["state"]).run }.to output("Completions are linked.\n").to_stdout
    end
  end

  describe "unlink" do
    it "stops linking completions", :aggregate_failures do
      Homebrew::Settings.write(:linkcompletions, true)

      expect { described_class.new(["unlink"]).run }.to output("Completions are no longer linked.\n").to_stdout
      expect(Homebrew::Completions.link_completions?).to be(false)
    end
  end
end
