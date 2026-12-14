# typed: true
# frozen_string_literal: true

require "bump_version_parser"

RSpec.describe Homebrew::BumpVersionParser do
  let(:general_version) { "1.2.3" }
  let(:intel_version) { "2.3.4" }
  let(:arm_version) { "3.4.5" }

  context "when initializing with no versions" do
    it "raises a usage error" do
      expect do
        described_class.new
      end.to raise_error(UsageError,
                         "Invalid usage: `--version` must not be empty.")
    end
  end

  context "when initializing with only an arm version" do
    let(:new_version_arm) { described_class.new(arm: arm_version) }

    it "correctly parses arm version" do
      expect(new_version_arm.arm).to eq(Cask::DSL::Version.new(arm_version.to_s))
    end
  end

  context "when initializing with only an intel version" do
    let(:new_version_intel) { described_class.new(intel: intel_version) }

    it "correctly parses intel version" do
      expect(new_version_intel.intel).to eq(Cask::DSL::Version.new(intel_version.to_s))
    end
  end

  context "when initializing with only a Linux ARM version" do
    let(:new_version_linux_arm) { described_class.new(linux_arm: arm_version) }

    it "correctly parses the Linux ARM version" do
      expect(new_version_linux_arm.linux_arm).to eq(Cask::DSL::Version.new(arm_version.to_s))
    end
  end

  context "when initializing with only a Linux Intel version" do
    let(:new_version_linux_intel) { described_class.new(linux_intel: intel_version) }

    it "correctly parses the Linux Intel version" do
      expect(new_version_linux_intel.linux_intel).to eq(Cask::DSL::Version.new(intel_version.to_s))
    end
  end

  context "when initializing with arm and intel versions" do
    let(:new_version_arm_intel) { described_class.new(arm: arm_version, intel: intel_version) }

    it "correctly parses arm and intel versions" do
      expect(new_version_arm_intel).to have_attributes(
        arm:   eq(Cask::DSL::Version.new(arm_version.to_s)),
        intel: eq(Cask::DSL::Version.new(intel_version.to_s)),
      )
    end
  end

  context "when initializing with all versions" do
    let(:new_version) { described_class.new(general: general_version, arm: arm_version, intel: intel_version) }
    let(:new_version_version) do
      described_class.new(
        general: Version.new(general_version),
        arm:     Version.new(arm_version),
        intel:   Version.new(intel_version),
      )
    end

    it "parses both strings and Version objects" do
      expect([new_version, new_version_version]).to all(
        have_attributes(
          general: Cask::DSL::Version.new(general_version),
          arm:     Cask::DSL::Version.new(arm_version),
          intel:   Cask::DSL::Version.new(intel_version),
        ),
      )
    end

    context "when the version is latest" do
      it "returns a version object for latest" do
        new_version = described_class.new(general: "latest")
        expect(new_version.general.to_s).to eq("latest")
      end

      it "returns a version object for the given version when the version is not latest" do
        new_version = described_class.new(general: general_version)
        expect(new_version.general.to_s).to eq(general_version)
      end
    end

    context "when checking if VersionParser is blank" do
      it "returns false if any version is present" do
        new_version = described_class.new(general: general_version.to_s, arm: "", intel: "")
        expect(new_version.blank?).to be(false)
      end
    end
  end

  describe "#==" do
    let(:new_version) { described_class.new(general: general_version, arm: arm_version, intel: intel_version) }

    context "when other object is not a `BumpVersionParser`" do
      it "returns false" do
        expect(new_version == Version.new("1.2.3")).to be(false)
      end
    end

    context "when comparing objects with equal versions" do
      it "returns true" do
        same_version = described_class.new(general: general_version, arm: arm_version,
                                           intel: intel_version)
        expect(new_version == same_version).to be(true)
      end
    end

    context "when comparing objects with different versions" do
      test_each([
        { general: "3.2.1" },
        { arm: "4.3.2" },
        { intel: "5.4.3" },
        { general: "3.2.1", arm: "4.3.2" },
        { arm: "4.3.2", intel: "5.4.3" },
        { general: "3.2.1", intel: "5.4.3" },
      ]) do |differences|
        it "returns false when #{differences.keys.join(" and ")} differ" do
          expect(new_version == described_class.new(general: general_version, arm: arm_version,
                                                    intel: intel_version, **differences)).to be(false)
        end
      end
    end
  end
end
