# typed: true
# frozen_string_literal: true

require "requirements/arch_requirement"

RSpec.describe ArchRequirement do
  subject(:requirement) { described_class.new([Hardware::CPU.type]) }

  describe "#satisfied?" do
    it "supports architecture symbols" do
      expect(requirement).to be_satisfied
    end
  end

  describe "#message" do
    it "names the required architecture" do
      expect(described_class.new([:arm64]).message).to eq("The arm64 architecture is required for this software.")
    end
  end

  describe "#inspect" do
    it "shows the required architecture and the remaining tags" do
      expect(described_class.new([:arm64, :build]).inspect).to eq('#<ArchRequirement: arch="arm64" [:build]>')
    end
  end

  describe "#platform_supported?" do
    subject(:requirement) { described_class.new([:arm64]) }

    test_each([[:arm64_sonoma, true], [:arm64_linux, true], [:sonoma, false]]) do |(tag, supported)|
      it "is #{supported} on #{tag}" do
        expect(requirement.platform_supported?(Utils::Bottles::Tag.from_symbol(tag))).to be(supported)
      end
    end
  end

  describe "#==" do
    it "distinguishes requirements on different architectures" do
      expect(described_class.new([:arm64])).not_to eq(described_class.new([:x86_64]))
    end
  end

  describe "#eql?" do
    it "distinguishes requirements on different architectures" do
      expect(described_class.new([:arm64])).not_to eql(described_class.new([:x86_64]))
    end
  end
end
