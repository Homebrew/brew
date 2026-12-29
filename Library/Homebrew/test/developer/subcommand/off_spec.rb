# typed: strict
# frozen_string_literal: true

require "cmd/developer"

RSpec.describe Homebrew::Cmd::Developer::OffSubcommand do
  describe "#run" do
    it "forgets that developer mode was on", :aggregate_failures do
      ENV.delete("HOMEBREW_DEVELOPER")
      expect(Homebrew::Settings).to receive(:delete).with("devcmdrun")

      expect { described_class.new(Homebrew::CLI::Args.new).run }.not_to output.to_stdout
    end

    it "explains that `HOMEBREW_DEVELOPER` still enables developer mode" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      allow(Homebrew::Settings).to receive(:delete)

      expect { described_class.new(Homebrew::CLI::Args.new).run }
        .to output("To fully disable developer mode, you must unset HOMEBREW_DEVELOPER.\n").to_stdout
    end
  end
end
