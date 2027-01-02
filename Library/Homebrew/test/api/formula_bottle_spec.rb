# typed: strict
# frozen_string_literal: true

require "api"
require "api/formula_bottle"

RSpec.describe Homebrew::API::FormulaBottle do
  describe "::bottle" do
    it "downloads the bottle from a custom bottle domain" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example.com/bottles"
      formula_struct = Homebrew::API::FormulaStruct.deserialize({
        "desc"                 => "sample formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "abc123",
        "stable_version"       => "1.0.0",
        "stable_url_args"      => ["https://example.com/sample-1.0.0.tar.gz"],
        "bottle_checksum"      => TEST_SHA256,
        "bottle_tag"           => ":all",
      })

      expect(described_class.bottle(name: "sample", formula_struct:)&.url)
        .to eq("https://mirror.example.com/bottles/sample-1.0.0.all.bottle.tar.gz")
    end
  end
end
