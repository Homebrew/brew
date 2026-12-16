# typed: strict
# frozen_string_literal: true

require "utils/gem_setup"

RSpec.describe Utils::GemSetup do
  describe "::valid_gem_groups" do
    it "loads Bundler through the RubyGems require hook" do
      expect(described_class).to receive(:require).with("bundler").and_call_original

      described_class.valid_gem_groups
    end
  end
end
