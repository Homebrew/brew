# typed: strict
# frozen_string_literal: true

require "extend/object/deep_dup"

RSpec.describe Object do
  describe "#deep_dup" do
    it "returns a named module itself" do
      expect(Comparable.deep_dup).to equal(Comparable)
    end

    it "copies an anonymous class", :aggregate_failures do
      anonymous_class = Class.new

      copy = anonymous_class.deep_dup

      expect(copy).to be_a(Class)
      expect(copy).not_to equal(anonymous_class)
    end

    it "copies hash keys that are neither strings nor symbols", :aggregate_failures do
      key = ["a"]
      hash = { key => "value" }

      copy = hash.deep_dup

      expect(copy).to eq(hash)
      expect(copy.keys.first).not_to equal(key)
    end

    it "keeps array elements that are not objects" do
      basic_object = BasicObject.new

      expect([basic_object].deep_dup.first.equal?(basic_object)).to be(true)
    end
  end
end
