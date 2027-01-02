# typed: strict
# frozen_string_literal: true

require "cmd/developer"

RSpec.describe Homebrew::Cmd::Developer::StateSubcommand do
  describe "#run" do
    before do
      ENV.delete("HOMEBREW_DEVELOPER")
      ENV.delete("HOMEBREW_UPDATE_TO_TAG")
      allow(Homebrew::Settings).to receive(:read).with("devcmdrun").and_return(nil)
    end

    it "explains that `HOMEBREW_DEVELOPER` enables developer mode" do
      ENV["HOMEBREW_DEVELOPER"] = "1"

      expect { described_class.new(Homebrew::CLI::Args.new).run }.to output(<<~EOS).to_stdout
        Developer mode is enabled because HOMEBREW_DEVELOPER is set.
        `brew update` will update to the latest commit on the `main` branch.
      EOS
    end

    it "explains that a developer command enabled developer mode" do
      allow(Homebrew::Settings).to receive(:read).with("devcmdrun").and_return("true")

      expect { described_class.new(Homebrew::CLI::Args.new).run }.to output(<<~EOS).to_stdout
        Developer mode is enabled because a developer command or `brew developer on` was run.
        `brew update` will update to the latest commit on the `main` branch.
      EOS
    end

    it "explains that `HOMEBREW_UPDATE_TO_TAG` keeps updates on stable tags" do
      ENV["HOMEBREW_DEVELOPER"] = "1"
      ENV["HOMEBREW_UPDATE_TO_TAG"] = "1"

      expect { described_class.new(Homebrew::CLI::Args.new).run }.to output(<<~EOS).to_stdout
        Developer mode is enabled because HOMEBREW_DEVELOPER is set.
        However, `brew update` will update to the latest stable tag because HOMEBREW_UPDATE_TO_TAG is set.
      EOS
    end
  end
end
