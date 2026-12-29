# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::InstallStepsHelper do
  describe "#official_homebrew_tap?" do
    it "only matches files in an official Homebrew tap", :aggregate_failures do
      # The helper is an instance method of the cops that include the module.
      cop = RuboCop::Cop::Cask::InstallSteps.new

      expect(cop.official_homebrew_tap?("/Taps/homebrew/homebrew-cask/Casks/f/foo.rb")).to be true
      expect(cop.official_homebrew_tap?("/Taps/example/homebrew-cask/Casks/f/foo.rb")).to be false
    end
  end
end
