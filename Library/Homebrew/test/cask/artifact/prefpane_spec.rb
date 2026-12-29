# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Prefpane do
  describe "::english_name" do
    it "describes the artifact as a Preference Pane" do
      expect(described_class.english_name).to eq("Preference Pane")
    end
  end
end
