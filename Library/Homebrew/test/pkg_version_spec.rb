# typed: true
# frozen_string_literal: true

require "pkg_version"

RSpec.describe PkgVersion do
  describe "::parse" do
    test_each([
      ["1.0_1", "1.0", 1],
      ["1.0", "1.0", 0],
      ["1.0_0", "1.0", 0],
      ["2.1.4_0", "2.1.4", 0],
      ["1.0.1e_1", "1.0.1e", 1],
    ]) do |(input, version, revision)|
      it "parses #{input}" do
        expect(described_class.parse(input)).to eq(described_class.new(Version.new(version), revision))
      end
    end
  end

  specify "#==", :aggregate_failures do
    expect(described_class.parse("1.0_0")).to eq described_class.parse("1.0")
    version_to_compare = described_class.parse("1.0_1")
    expect(version_to_compare == described_class.parse("1.0_1")).to be true
    expect(version_to_compare == described_class.parse("1.0_2")).to be false
  end

  describe "#>" do
    it "returns true if the left version is bigger than the right" do
      expect(described_class.parse("1.1")).to be > described_class.parse("1.0_1")
    end

    it "returns true if the left version is HEAD" do
      expect(described_class.parse("HEAD")).to be > described_class.parse("1.0")
    end
  end

  describe "#<" do
    it "returns true if the left version is smaller than the right" do
      expect(described_class.parse("1.0_1")).to be < described_class.parse("2.0_1")
    end

    it "returns true if the right version is HEAD" do
      expect(described_class.parse("1.0")).to be < described_class.parse("HEAD")
    end
  end

  describe "#<=>" do
    it "returns nil if the comparison fails" do
      expect(Object.new <=> described_class.new(Version.new("1.0"), 0)).to be_nil
    end
  end

  describe "#to_s" do
    test_each([
      ["1.0", 0, "1.0"],
      ["1.0", 1, "1.0_1"],
      ["HEAD", 1, "HEAD_1"],
      ["HEAD-ffffff", 1, "HEAD-ffffff_1"],
    ]) do |(version, revision, expected)|
      it "formats #{version} revision #{revision}" do
        expect(described_class.new(Version.new(version), revision).to_s).to eq(expected)
      end
    end
  end

  describe "#hash" do
    let(:version_one_revision_one) { described_class.new(Version.new("1.0"), 1) }
    let(:version_one_dot_one_revision_one) { described_class.new(Version.new("1.1"), 1) }
    let(:version_one_revision_zero) { described_class.new(Version.new("1.0"), 0) }

    it "returns a hash based on the version and revision", :aggregate_failures do
      expect(version_one_revision_one.hash).to eq(described_class.new(Version.new("1.0"), 1).hash)
      expect(version_one_revision_one.hash).not_to eq(version_one_dot_one_revision_one.hash)
      expect(version_one_revision_one.hash).not_to eq(version_one_revision_zero.hash)
    end
  end

  describe "#version" do
    it "returns package version" do
      expect(described_class.parse("1.2.3_4").version).to eq Version.new("1.2.3")
    end
  end

  describe "#revision" do
    it "returns package revision" do
      expect(described_class.parse("1.2.3_4").revision).to eq 4
    end
  end

  describe "#major" do
    it "returns major version token" do
      expect(described_class.parse("1.2.3_4").major).to eq Version::Token.create("1")
    end
  end

  describe "#minor" do
    it "returns minor version token" do
      expect(described_class.parse("1.2.3_4").minor).to eq Version::Token.create("2")
    end
  end

  describe "#patch" do
    it "returns patch version token" do
      expect(described_class.parse("1.2.3_4").patch).to eq Version::Token.create("3")
    end
  end

  describe "#major_minor" do
    it "returns major.minor version" do
      expect(described_class.parse("1.2.3_4").major_minor).to eq Version.new("1.2")
    end
  end

  describe "#major_minor_patch" do
    it "returns major.minor.patch version" do
      expect(described_class.parse("1.2.3_4").major_minor_patch).to eq Version.new("1.2.3")
    end
  end
end
