# typed: strict
# frozen_string_literal: true

require "test_bot"

RSpec.describe Homebrew::TestBot::Test do
  describe "#test" do
    it "converts Pathname arguments to strings" do
      # Regression test: callers like TestCleanup pass Pathname objects (e.g. repository)
      # as positional arguments. The `test` method must coerce them to String before
      # forwarding to Step.new, which expects T::Array[String].
      test_instance = described_class.new(dry_run: true)

      step = test_instance.test("git", "-C", Pathname.new("/some/path"), "status")

      expect([step.command, step]).to match([eq(["git", "-C", "/some/path", "status"]), be_passed])
    end

    it "allows nil environment values" do
      test_instance = described_class.new(dry_run: true)

      step = test_instance.test("brew", "install", env: { "HOMEBREW_DEVELOPER" => nil })

      expect(step).to be_passed
    end

    it "reports the step's result to analytics when enabled" do
      ENV["HOMEBREW_TEST_BOT_ANALYTICS"] = "1"
      test_instance = described_class.new(dry_run: true)

      expect(Utils::Analytics).to receive(:report_test_bot_test).with("style testball", true)

      test_instance.test("brew", "style", "testball", report_analytics: true)
    end
  end
end
