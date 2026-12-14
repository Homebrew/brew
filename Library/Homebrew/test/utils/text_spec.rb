# typed: strict
# frozen_string_literal: true

require "utils/text"

RSpec.describe Utils::Text do
  describe ".to_sentence" do
    test_each([
      [[], ""],
      [["one"], "one"],
      [["one", "two"], "one and two"],
      [["one", "two", "three"], "one, two and three"],
      [[1], "1"],
      [[nil, "one", "", "two", "three"], ", one, , two and three"],
    ]) do |words, sentence|
      it "joins #{words.inspect}" do
        expect(described_class.to_sentence(words)).to eq(sentence)
      end
    end

    it "uses the specified conjunction" do
      expect(described_class.to_sentence(["one", "two", "three"], conjunction: "or")).to eq("one, two or three")
    end

    test_each([[""], ["one"], ["one", "two"], ["one", "two", "three"]]) do |words|
      it "returns a mutable string for #{words.inspect}" do
        expect(described_class.to_sentence(words)).not_to be_frozen
      end
    end

    it "creates a new string" do
      elements = ["one"]
      expect(described_class.to_sentence(elements).object_id).not_to eq(elements[0].object_id)
    end
  end
end
