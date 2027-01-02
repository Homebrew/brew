# typed: strict
# frozen_string_literal: true

require "dependency"

RSpec.describe UsesFromMacOSDependency do
  sig { returns(UsesFromMacOSDependency) }
  subject(:dependency) { described_class.new("testball", bounds: { since: :sonoma }) }

  sig { returns(Formula) }
  let(:testball) { formula("testball", url: "https://brew.sh/testball-1.0.tgz") }

  describe "#==" do
    it "differs from a plain dependency with the same name and tags" do
      expect(dependency).not_to eq(Dependency.new("testball"))
    end
  end

  describe "#use_macos_install?" do
    it "compares the bound with the macOS version a bottle was built on", :aggregate_failures do
      Homebrew::SimulateSystem.with(os: :sequoia) do
        expect(dependency.use_macos_install?(bottle_os_version: "macOS 14")).to be(true)
        expect(dependency.use_macos_install?(bottle_os_version: "macOS 13")).to be(false)
      end
    end

    it "assumes the oldest macOS version when simulating macOS without a version", :aggregate_failures do
      Homebrew::SimulateSystem.with(os: :macos) do
        expect(dependency.use_macos_install?).to be(false)
        expect(described_class.new("testball", bounds: {}).use_macos_install?).to be(true)
      end
    end
  end

  describe "#installed?" do
    before { stub_formula_loader(testball) }

    it "is true without an installed formula when macOS provides the dependency" do
      expect(Homebrew::SimulateSystem.with(os: :sonoma) { dependency.installed? }).to be(true)
    end

    it "is false without an installed formula when macOS does not provide the dependency" do
      expect(Homebrew::SimulateSystem.with(os: :linux) { dependency.installed? }).to be(false)
    end

    it "is true for an installed formula when macOS does not provide the dependency" do
      (testball.prefix/"bin").mkpath
      testball.opt_prefix.dirname.mkpath
      FileUtils.ln_s testball.prefix, testball.opt_prefix

      expect(Homebrew::SimulateSystem.with(os: :linux) { dependency.installed? }).to be(true)
    end
  end
end
