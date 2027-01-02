# typed: strict
# frozen_string_literal: true

require "package_json"

RSpec.describe Homebrew::PackageJSON do
  describe ".decode" do
    it "allows comments and trailing commas only in JSONC", :aggregate_failures do
      source = '{ /* comment */ "version": "1", }'
      expect(described_class.decode(source, jsonc: true)).to eq("version" => "1")
      expect { described_class.decode(source, jsonc: false) }.to raise_error(JSON::ParserError)
    end
  end

  describe ".validate!" do
    sig { returns(Homebrew::PackageJSON::Data) }
    let(:recipe) do
      { "name" => "demo", "version" => "1", "url" => "file:///tmp/demo", "sha256" => "a" * 64,
        "desc" => "Example", "homepage" => "https://example.org", "install" => ["go build"] }
    end

    sig { void }
    def validate_recipe
      described_class.validate!(recipe, path: Pathname("demo.jsonc"), identity: "name", keys: ["install"])
    end

    it "removes only the verified name before passing the recipe to the loader" do
      expected = recipe.except("name")
      validate_recipe
      expect(recipe).to eq(expected)
    end

    test_each([
      ["name", "other", /must match the filename/],
      ["version", "../1", /Invalid version/],
      ["url", "https://?", /Invalid URL/],
      ["homepage", "http://example.org/a b", /bad URI/],
      ["desc", "a\0b", /Invalid string for desc/],
      ["sha256", "a" * 63, /Expected a SHA-256 checksum/],
      ["unknown", true, /Unknown JSON keys/],
    ]) do |key, value, error|
      it "rejects an invalid #{key}" do
        recipe[key] = value
        expect { validate_recipe }.to raise_error(ArgumentError, error)
      end
    end
  end

  describe ".integer" do
    it "accepts non-negative integers without coercion", :aggregate_failures do
      expect(described_class.integer(0, "revision")).to eq(0)
      expect { described_class.integer(-1, "revision") }.to raise_error(ArgumentError)
      expect { described_class.integer("1", "revision") }.to raise_error(ArgumentError)
    end
  end

  describe ".strings" do
    it "validates each entry in a string array", :aggregate_failures do
      expect(described_class.strings(["Demo"], "name")).to eq(["Demo"])
      expect { described_class.strings(["Demo", false], "name") }.to raise_error(ArgumentError)
      expect { described_class.strings("Demo", "name") }.to raise_error(ArgumentError)
    end
  end
end
