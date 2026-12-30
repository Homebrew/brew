# typed: strict
# frozen_string_literal: true

require "utils/bottles"

RSpec.describe Utils::Bottles::Tag do
  it "can parse macOS symbols with archs" do
    symbol = :arm64_big_sur
    tag = described_class.from_symbol(symbol)
    expect(tag).to have_attributes(
      system:           :big_sur,
      arch:             :arm64,
      to_macos_version: eq(MacOSVersion.from_symbol(:big_sur)),
      macos?:           be(true),
      linux?:           be(false),
      to_sym:           eq(symbol),
    )
  end

  it "can parse macOS symbols without archs" do
    symbol = :big_sur
    tag = described_class.from_symbol(symbol)
    expect(tag).to have_attributes(
      system:           :big_sur,
      arch:             :x86_64,
      to_macos_version: eq(MacOSVersion.from_symbol(:big_sur)),
      macos?:           be(true),
      linux?:           be(false),
      to_sym:           eq(symbol),
    )
  end

  it "can parse Linux symbols", :aggregate_failures do
    symbol = :x86_64_linux
    tag = described_class.from_symbol(symbol)
    expect(tag.system).to eq(:linux)
    expect(tag.arch).to eq(:x86_64)
    expect { tag.to_macos_version }.to raise_error(MacOSVersion::Error)
    expect(tag.macos?).to be false
    expect(tag.linux?).to be true
    expect(tag.to_sym).to eq(symbol)
  end

  describe ".from_arg" do
    it "parses an explicit tag argument" do
      expect(described_class.from_arg(:arm64_big_sur, os: :monterey, arch: :x86_64))
        .to eq(described_class.new(system: :big_sur, arch: :arm64))
    end

    it "builds from the given os and arch when no argument is passed" do
      expect(described_class.from_arg(nil, os: :monterey, arch: :arm64))
        .to eq(described_class.new(system: :monterey, arch: :arm64))
    end
  end

  describe "#==" do
    it "compares using the standardized arch" do
      monterey_intel = described_class.new(system: :monterey, arch: :intel)
      monterex_x86_64 = described_class.new(system: :monterey, arch: :x86_64)

      expect(monterey_intel).to eq monterex_x86_64
    end

    it "does not equal an object that is neither a tag nor a symbol" do
      expect(described_class.from_symbol(:sequoia)).not_to eq("sequoia")
    end
  end

  describe "#eql?" do
    it "does not match the tag's symbol, unlike #==" do
      expect(described_class.from_symbol(:sequoia)).not_to eql(:sequoia)
    end
  end

  describe "#default_prefix" do
    before do
      stub_const("HOMEBREW_LINUX_DEFAULT_PREFIX", "/linux")
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", "/macos-arm")
      stub_const("HOMEBREW_DEFAULT_PREFIX", "/macos-intel")
    end

    test_each_hash({
      arm64_linux:   "/linux",
      x86_64_linux:  "/linux",
      arm64_sequoia: "/macos-arm",
      sequoia:       "/macos-intel",
    }) do |tag, prefix|
      it "is the #{prefix} prefix for #{tag}" do
        expect(described_class.from_symbol(tag).default_prefix).to eq(prefix)
      end
    end

    it "raises when the default prefix for the platform is unknown" do
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", nil)

      expect { described_class.from_symbol(:arm64_sequoia).default_prefix }
        .to raise_error(RuntimeError, /No default prefix is known for arm64_sequoia/)
    end
  end

  describe "#standardized_arch" do
    test_each([[:intel, :x86_64], [:arm, :arm64]]) do |arch, expected|
      it "standardises #{arch} to #{expected}" do
        expect(described_class.new(system: :all, arch:).standardized_arch).to eq(expected)
      end
    end
  end

  describe "#padded_prefix" do
    it "returns distinct 64-byte prefixes for supported bottle platforms" do
      prefixes = [:arm64_tahoe, :arm64_linux, :x86_64_linux].map do |tag|
        described_class.from_symbol(tag).padded_prefix
      end

      expect([prefixes.uniq.length, *prefixes.map { |prefix| prefix&.bytesize }]).to eq([3, 64, 64, 64])
    end

    it "returns nil for Intel macOS" do
      expect(described_class.from_symbol(:tahoe).padded_prefix).to be_nil
    end
  end
end
