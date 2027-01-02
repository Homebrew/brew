# typed: strict
# frozen_string_literal: true

require "keg_only_reason"

RSpec.describe KegOnlyReason do
  describe "#to_s" do
    it "returns the reason provided" do
      r = described_class.new :provided_by_macos, "test"
      expect(r.to_s).to eq("test")
    end

    it "returns a default message when no reason is provided" do
      r = described_class.new :provided_by_macos, ""
      expect(r.to_s).to eq("macOS already provides this software")
    end

    it "returns a default message for software shadowed by macOS" do
      expect(described_class.new(:shadowed_by_macos, "").to_s).to eq("macOS provides similar software")
    end
  end

  describe "#to_hash" do
    it "inspects a symbol reason and keeps a string reason", :aggregate_failures do
      expect(described_class.new(:versioned_formula, "").to_hash)
        .to eq("reason" => ":versioned_formula", "explanation" => "")
      expect(described_class.new("it conflicts", "test").to_hash)
        .to eq("reason" => "it conflicts", "explanation" => "test")
    end
  end
end
