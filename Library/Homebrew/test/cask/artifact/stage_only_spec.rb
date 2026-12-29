# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::StageOnly, :cask do
  sig { returns(Cask::Cask) }
  let(:cask) { Cask::CaskLoader.from_path(cask_path("stage-only")) }

  describe "::from_args" do
    it "rejects any argument other than true" do
      expect { described_class.from_args(cask, false) }
        .to raise_error(Cask::CaskInvalidError, /'stage_only' takes only a single argument: true/)
    end
  end

  describe "#to_a" do
    it "returns the stanza's only valid argument" do
      expect(described_class.from_args(cask, true).to_a).to eq([true])
    end
  end

  describe "#summarize" do
    it "summarises the stanza as true" do
      expect(described_class.from_args(cask, true).summarize).to eq("true")
    end
  end
end
