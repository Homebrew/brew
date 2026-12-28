# typed: strict
# frozen_string_literal: true

RSpec.describe Cask::Artifact::ShellCompletion, :cask do
  describe "#target" do
    it "cannot be resolved without a shell-specific subclass" do
      artifact = described_class.new(Cask::CaskLoader.from_path(cask_path("basic-cask")), "tool.completion")

      expect { artifact.target }.to raise_error(
        Cask::CaskInvalidError, "Cask 'basic-cask' definition is invalid: Shell completion without shell info"
      )
    end
  end
end
