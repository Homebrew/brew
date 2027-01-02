# typed: strict
# frozen_string_literal: true

require "source_location"

RSpec.describe Homebrew::SourceLocation do
  describe "#to_s" do
    it "appends the column to the line only when there is one", :aggregate_failures do
      expect(described_class.new(12).to_s).to eq("12")
      expect(described_class.new(12, 3).to_s).to eq("12:3")
    end
  end
end
