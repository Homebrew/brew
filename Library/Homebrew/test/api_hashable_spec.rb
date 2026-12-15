# typed: true
# frozen_string_literal: true

require "formula"

RSpec.describe APIHashable do
  describe "#deep_remove_placeholders" do
    it "replaces placeholders in nested strings" do
      hash = {
        "caveats" => "#{HOMEBREW_PREFIX_PLACEHOLDER}/bin and #{HOMEBREW_CELLAR_PLACEHOLDER}/foo",
        "paths"   => ["#{HOMEBREW_HOME_PLACEHOLDER}/.foo"],
      }

      expect(Formula.deep_remove_placeholders(hash)).to eq(
        "caveats" => "#{HOMEBREW_PREFIX}/bin and #{HOMEBREW_CELLAR}/foo",
        "paths"   => ["#{Dir.home}/.foo"],
      )
    end

    it "returns strings without placeholders unchanged" do
      string = "https://example.com/foo-1.0.tar.gz"
      expect(Formula.deep_remove_placeholders([string])).to eq([string])
    end

    it "returns unfrozen copies of strings without placeholders" do
      expect(Formula.deep_remove_placeholders(["frozen"]).fetch(0)).not_to be_frozen
    end
  end
end
