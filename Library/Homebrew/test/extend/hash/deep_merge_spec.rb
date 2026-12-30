# typed: strict
# frozen_string_literal: true

require "extend/hash/deep_merge"

RSpec.describe Hash do
  describe "#deep_merge" do
    it "resolves conflicting values in nested hashes with the block" do
      hash = { a: 100, b: 200, c: { c1: 100 } }
      other_hash = { b: 250, c: { c1: 200 } }

      expect(hash.deep_merge(other_hash) { |_key, value, other_value| value + other_value })
        .to eq({ a: 100, b: 450, c: { c1: 300 } })
    end
  end
end
