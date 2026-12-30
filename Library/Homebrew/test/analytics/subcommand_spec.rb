# typed: strict
# frozen_string_literal: true

require "cmd/analytics"
require "settings"

RSpec.describe Homebrew::Cmd::Analytics do
  before do
    ENV.delete("HOMEBREW_NO_ANALYTICS")
    Homebrew::Settings.clear_cache
    HOMEBREW_REPOSITORY.cd { system "git", "init", "--quiet" }
  end

  describe "state" do
    it "reports analytics as enabled by default" do
      expect { described_class.new(["state"]).run }.to output("InfluxDB analytics are enabled.\n").to_stdout
    end

    it "reports analytics as disabled once they have been turned off" do
      described_class.new(["off"]).run

      expect { described_class.new(["state"]).run }.to output("InfluxDB analytics are disabled.\n").to_stdout
    end
  end

  describe "on" do
    it "turns analytics back on" do
      described_class.new(["off"]).run

      expect { described_class.new(["on"]).run }.to change(Utils::Analytics, :disabled?).from(true).to(false)
    end
  end
end
