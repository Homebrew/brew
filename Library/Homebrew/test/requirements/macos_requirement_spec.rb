# typed: true
# frozen_string_literal: true

require "requirements/macos_requirement"

RSpec.describe MacOSRequirement do
  subject(:requirement) { described_class.new }

  let(:macos_oldest_allowed) { MacOSVersion.new(HOMEBREW_MACOS_OLDEST_ALLOWED) }
  let(:macos_newest_allowed) { MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED) }
  let(:tahoe_major) { MacOSVersion.new("26.0") }

  it "disables Catalina requirements" do
    expect { described_class.new([:catalina]) }
      .to raise_error(MethodDeprecatedError, /`depends_on macos: :catalina`.*disabled/)
  end

  it "disables Catalina requirements when parsed from the DSL" do
    expect { described_class.parse([:catalina], comparator: ">=") }
      .to raise_error(MethodDeprecatedError, /`depends_on macos: :catalina`.*disabled/)
  end

  it "tracks every retired macOS release" do
    expect(MacOSVersion::RELEASES.keys - MacOSVersion::SYMBOLS.keys).to match_array(
      MacOSRequirement::DISABLED_MACOS_VERSIONS + MacOSRequirement::DEPRECATED_MACOS_VERSIONS,
    )
  end

  describe "#satisfied?" do
    context "when running on macOS", :needs_macos do
      it "returns true" do
        expect(requirement.satisfied?).to be true
      end

      it "supports version symbols" do
        requirement = described_class.new([MacOS.version.to_sym])
        expect(requirement).to be_satisfied
      end

      it "supports maximum versions" do
        requirement = described_class.new([:big_sur], comparator: "<=")
        expect(requirement.satisfied?).to eq MacOS.version <= :big_sur
      end
    end

    context "when running on Linux", :needs_linux do
      let(:macos_newest_supported) { MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED) }

      it "returns false", :aggregate_failures do
        expect(requirement.satisfied?).to be false
        requirement = described_class.new([macos_newest_supported.to_sym])
        expect(requirement.satisfied?).to be false
        requirement = described_class.new([macos_newest_supported.to_sym], comparator: "<=")
        expect(requirement.satisfied?).to be false
      end
    end
  end

  it "limits the maximum version" do
    expect(described_class.new([:tahoe], comparator: "<="))
      .to have_attributes(minimum_version: macos_oldest_allowed, maximum_version: tahoe_major)
  end

  def min_requirement = described_class.new([:tahoe], comparator: ">=")
  def exact_requirement = described_class.new([:tahoe], comparator: "==")
  def range_requirement = described_class.new([[:sonoma, :tahoe]], comparator: "==")

  it "reports the minimum and maximum versions", :aggregate_failures do
    expect(requirement).to have_attributes(minimum_version: macos_oldest_allowed,
                                           maximum_version: macos_newest_allowed)
    expect(min_requirement).to have_attributes(minimum_version: tahoe_major, maximum_version: macos_newest_allowed)
    expect(exact_requirement).to have_attributes(minimum_version: tahoe_major, maximum_version: tahoe_major)
    expect(range_requirement).to have_attributes(minimum_version: "14", maximum_version: tahoe_major)
  end

  specify "#allows?", :aggregate_failures do
    expect(requirement.allows?(tahoe_major)).to be true
    expect(described_class.new([:sequoia], comparator: "<=").allows?(tahoe_major)).to be false
    expect(described_class.new([:ventura], comparator: ">=").allows?(tahoe_major)).to be true
    expect(exact_requirement.allows?(tahoe_major)).to be true
    expect(range_requirement.allows?(tahoe_major)).to be true
  end

  describe "#message" do
    def max_requirement = described_class.new([:monterey], comparator: "<=")

    context "when running on macOS", :needs_macos do
      it "describes the supported formula versions", :aggregate_failures do
        expect(min_requirement.message).to eq "This formula does not run on macOS versions older than Tahoe."
        expect(requirement.message).to eq "This formula requires macOS."
      end

      it "describes the supported cask versions", :aggregate_failures do
        expect(min_requirement.message(type: :cask))
          .to eq "This cask does not run on macOS versions older than Tahoe."
        expect(max_requirement.message(type: :cask))
          .to eq "This cask does not run on macOS versions newer than Monterey."
        expect(requirement.message(type: :cask)).to eq "This cask requires macOS."
      end
    end

    context "when running on Linux", :needs_linux do
      it "always outputs incompatible OS", :aggregate_failures do
        expect(min_requirement.message).to eq "This formula requires macOS."
        expect(min_requirement.message(type: :cask)).to eq "This cask requires macOS."
        expect(max_requirement.message(type: :cask)).to eq "This cask requires macOS."
        expect(requirement.message).to eq "This formula requires macOS."
        expect(requirement.message(type: :cask)).to eq "This cask requires macOS."
      end
    end
  end

  describe "#platform_supported?" do
    subject(:requirement) { described_class.new([:sonoma]) }

    test_each([[:arm64_sonoma, true], [:ventura, false], [:x86_64_linux, false]]) do |(tag, supported)|
      it "is #{supported} on #{tag}" do
        expect(requirement.platform_supported?(Utils::Bottles::Tag.from_symbol(tag))).to be(supported)
      end
    end

    it "is true on a macOS version too new to be known" do
      tag = Utils::Bottles::Tag.new(system: :dunno, arch: :arm64)

      expect(requirement.platform_supported?(tag)).to be(true)
    end

    it "is false on a system that is neither macOS nor Linux" do
      tag = Utils::Bottles::Tag.new(system: :generic, arch: :arm64)

      expect(requirement.platform_supported?(tag)).to be(false)
    end
  end
end
