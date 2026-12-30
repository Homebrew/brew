# typed: strict
# frozen_string_literal: true

require "utils/bottles"

RSpec.describe Utils::Bottles::TagSpecification do
  sig { returns(Utils::Bottles::TagSpecification) }
  subject(:specification) { described_class.new(tag:, checksum: Checksum.new("abc123"), cellar: :any) }

  sig { returns(Utils::Bottles::Tag) }
  let(:tag) { Utils::Bottles::Tag.from_symbol(:arm64_sequoia) }

  describe "#==" do
    it "only equals specifications with the same tag, checksums and cellar", :aggregate_failures do
      other_manifest = described_class.new(tag:, checksum: Checksum.new("abc123"), cellar: :any,
                                           manifest_checksum: Checksum.new("def456"))

      expect(specification).to eq(described_class.new(tag:, checksum: Checksum.new("abc123"), cellar: :any))
      expect(specification).not_to eq(other_manifest)
      expect(specification).not_to eq(tag)
    end
  end
end
