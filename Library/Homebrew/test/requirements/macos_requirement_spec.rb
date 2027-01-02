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

  it "deprecates a string comparison with a version number when parsed from the DSL" do
    expect { described_class.parse([">= 12"], comparator: ">=") }
      .to raise_error(MethodDeprecatedError, /string comparison format for `depends_on macos:` is deprecated/)
  end

  it "tracks every retired macOS release" do
    expect(MacOSVersion::RELEASES.keys - MacOSVersion::SYMBOLS.keys).to match_array(
      MacOSRequirement::DISABLED_MACOS_VERSIONS + MacOSRequirement::DEPRECATED_MACOS_VERSIONS,
    )
  end

  it "keeps its other tags after dropping a deprecated version from a list" do
    Homebrew.raise_deprecation_exceptions = false
    stub_const("MacOSRequirement::DEPRECATED_MACOS_VERSIONS", [:yosemite])

    expect(described_class.new([[:yosemite, :tahoe], :build], comparator: "==").tags).to eq([:build])
  end

  context "with a deprecated macOS version" do
    before do
      Homebrew.raise_deprecation_exceptions = false
      stub_const("MacOSRequirement::DEPRECATED_MACOS_VERSIONS", [:yosemite])
    end

    it "falls back to the oldest allowed version for a minimum requirement", :aggregate_failures do
      expect { expect(described_class.new([:yosemite]).minimum_version).to eq(macos_oldest_allowed) }
        .to output(/`depends_on macos: :yosemite` is deprecated/).to_stderr
    end

    it "drops the deprecated version from a list of exact versions", :aggregate_failures do
      expect do
        expect(described_class.new([[:yosemite, :tahoe]], comparator: "==").minimum_version).to eq(tahoe_major)
      end.to output(/`depends_on macos: :yosemite` is deprecated/).to_stderr
    end
  end

  describe "::parse" do
    before { Homebrew.raise_deprecation_exceptions = false }

    it "deprecates a string comparison with a version symbol but still parses it", :aggregate_failures do
      expect do
        expect(described_class.parse(["<= :tahoe"], comparator: ">="))
          .to eq(described_class.new([:tahoe], comparator: "<="))
      end.to output(/string comparison format .* is deprecated.*`depends_on maximum_macos: :tahoe`/m).to_stderr
    end

    it "deprecates a string comparison with a version number and rejects the version", :aggregate_failures do
      expect do
        # The signature rejects the version first when runtime type checks are on.
        expect { described_class.parse([">= 12"], comparator: ">=") }
          .to raise_error { |error| expect([TypeError, MacOSVersion::Error]).to include(error.class) }
      end.to output(/string comparison format for `depends_on macos:` is deprecated/).to_stderr
    end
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

  specify "#minimum_version", :aggregate_failures do
    no_requirement = described_class.new
    max_requirement = described_class.new([:tahoe], comparator: "<=")
    min_requirement = described_class.new([:tahoe], comparator: ">=")
    exact_requirement = described_class.new([:tahoe], comparator: "==")
    range_requirement = described_class.new([[:sonoma, :tahoe]], comparator: "==")
    expect(no_requirement.minimum_version).to eq macos_oldest_allowed
    expect(max_requirement.minimum_version).to eq macos_oldest_allowed
    expect(min_requirement.minimum_version).to eq tahoe_major
    expect(exact_requirement.minimum_version).to eq tahoe_major
    expect(range_requirement.minimum_version).to eq "14"
  end

  specify "#maximum_version", :aggregate_failures do
    no_requirement = described_class.new
    max_requirement = described_class.new([:tahoe], comparator: "<=")
    min_requirement = described_class.new([:tahoe], comparator: ">=")
    exact_requirement = described_class.new([:tahoe], comparator: "==")
    range_requirement = described_class.new([[:sonoma, :tahoe]], comparator: "==")
    expect(no_requirement.maximum_version).to eq macos_newest_allowed
    expect(max_requirement.maximum_version).to eq tahoe_major
    expect(min_requirement.maximum_version).to eq macos_newest_allowed
    expect(exact_requirement.maximum_version).to eq tahoe_major
    expect(range_requirement.maximum_version).to eq tahoe_major
  end

  specify "#allows?", :aggregate_failures do
    no_requirement = described_class.new
    max_requirement = described_class.new([:sequoia], comparator: "<=")
    min_requirement = described_class.new([:ventura], comparator: ">=")
    exact_requirement = described_class.new([:tahoe], comparator: "==")
    range_requirement = described_class.new([[:sonoma, :tahoe]], comparator: "==")
    expect(no_requirement.allows?(tahoe_major)).to be true
    expect(max_requirement.allows?(tahoe_major)).to be false
    expect(min_requirement.allows?(tahoe_major)).to be true
    expect(exact_requirement.allows?(tahoe_major)).to be true
    expect(range_requirement.allows?(tahoe_major)).to be true
  end

  describe "#message" do
    let(:min_requirement) { described_class.new([:tahoe], comparator: ">=") }
    let(:no_requirement) { described_class.new }

    def max_requirement = described_class.new([:monterey], comparator: "<=")

    context "when running on macOS", :needs_macos do
      it "reflects the dependent type", :aggregate_failures do
        expect(min_requirement.message)
          .to eq "This formula does not run on macOS versions older than Tahoe."
        expect(min_requirement.message(type: :cask))
          .to eq "This cask does not run on macOS versions older than Tahoe."
        expect(max_requirement.message(type: :cask))
          .to eq "This cask does not run on macOS versions newer than Monterey."
        expect(no_requirement.message).to eq "This formula requires macOS."
        expect(no_requirement.message(type: :cask)).to eq "This cask requires macOS."
      end
    end

    context "when running on Linux", :needs_linux do
      it "always outputs incompatible OS", :aggregate_failures do
        expect(min_requirement.message).to eq "This formula requires macOS."
        expect(min_requirement.message(type: :cask)).to eq "This cask requires macOS."
        expect(max_requirement.message(type: :cask)).to eq "This cask requires macOS."
        expect(no_requirement.message).to eq "This formula requires macOS."
        expect(no_requirement.message(type: :cask)).to eq "This cask requires macOS."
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
