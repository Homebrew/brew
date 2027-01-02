# typed: strict
# frozen_string_literal: true

require "formula_info"

RSpec.describe FormulaInfo do
  describe ".lookup", :integration_test do
    sig { returns(FormulaInfo) }
    let(:info) do
      setup_test_formula "testball"
      info = described_class.lookup("testball")
      raise "#{described_class}.lookup(testball) returned nil" if info.nil?

      info
    end

    it "tests the FormulaInfo class", :aggregate_failures do
      expect(info).to have_attributes({ revision: 0, bottle_tags: [], bottle_info: nil, bottle_info_any: nil,
                                        any_bottle_tag: nil })
      version = info.version(:stable)
      expect(version.to_s).to eq("0.1")
      expect(info.pkg_version).to eq(PkgVersion.new(version, 0))
    end
  end

  context "with stable bottles" do
    sig { returns(FormulaInfo) }
    let(:info) do
      described_class.new("bottle" => { "stable" => { "files" => {
        "arm64_big_sur" => { "cellar" => "any", "url" => "https://brew.sh/arm64_big_sur", "sha256" => "a" * 64 },
        "x86_64_linux"  => { "cellar" => "any", "url" => "https://brew.sh/x86_64_linux", "sha256" => "b" * 64 },
      } } })
    end

    it "lists the tags of its bottles" do
      expect(info.bottle_tags).to eq(["arm64_big_sur", "x86_64_linux"])
    end

    it "returns the URL and checksum of the bottle for a tag" do
      expect(info.bottle_info("x86_64_linux")).to eq("url" => "https://brew.sh/x86_64_linux", "sha256" => "b" * 64)
    end

    it "has no bottle information for a tag without a bottle" do
      expect(info.bottle_info("sonoma")).to be_nil
    end
  end
end
