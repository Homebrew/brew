# typed: strict
# frozen_string_literal: true

require "cmd/developer"

RSpec.describe Homebrew::Cmd::Developer::OnSubcommand do
  describe "#run" do
    it "records that developer mode is on", :aggregate_failures do
      ENV.delete("HOMEBREW_UPDATE_TO_TAG")
      expect(Homebrew::Settings).to receive(:write).with("devcmdrun", true)

      expect { described_class.new(Homebrew::CLI::Args.new).run }.not_to output.to_stdout
    end

    it "explains that `HOMEBREW_UPDATE_TO_TAG` still keeps updates on stable tags" do
      ENV["HOMEBREW_UPDATE_TO_TAG"] = "1"
      allow(Homebrew::Settings).to receive(:write)

      expect { described_class.new(Homebrew::CLI::Args.new).run }
        .to output("To fully enable developer mode, you must unset HOMEBREW_UPDATE_TO_TAG.\n").to_stdout
    end
  end
end
