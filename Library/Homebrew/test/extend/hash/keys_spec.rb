# typed: strict
# frozen_string_literal: true

require "extend/hash/keys"

RSpec.describe Hash do
  describe "#deep_transform_keys!" do
    it "converts the keys of nested hashes and arrays in place", :aggregate_failures do
      hash = { person: { name: "Rob", pets: [{ kind: "cat" }, "none"] } }

      result = hash.deep_transform_keys! { |key| key.to_s.upcase }

      expect(result).to equal(hash)
      expect(hash).to eq({ "PERSON" => { "NAME" => "Rob", "PETS" => [{ "KIND" => "cat" }, "none"] } })
    end
  end

  # A `BasicObject` is not an `Object` and needs these methods to be a key of an ordinary hash.
  sig { returns(T::Class[BasicObject]) }
  def basic_object_key_class
    Class.new(BasicObject) do
      define_method(:hash) { 0 }
      define_method(:eql?) { |other| equal?(other) }
    end
  end

  describe "#deep_stringify_keys" do
    it "raises a TypeError for a key that is not an Object" do
      hash = { basic_object_key_class.new => 1 }

      expect { hash.deep_stringify_keys }.to raise_error(TypeError, "Hash keys must be Objects")
    end
  end

  describe "#deep_symbolize_keys" do
    it "keeps a key that is not an Object" do
      key = basic_object_key_class.new

      symbolised_keys = { key => 1 }.deep_symbolize_keys.keys

      expect(symbolised_keys.map { |symbolised_key| key.equal?(symbolised_key) }).to eq([true])
    end

    it "keeps a string key that is not a valid symbol" do
      invalid_encoding_key = "\xFF"

      expect({ invalid_encoding_key => 1 }.deep_symbolize_keys).to eq({ invalid_encoding_key => 1 })
    end
  end
end
