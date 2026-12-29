# typed: true
# frozen_string_literal: true

require "livecheck/livecheck_version"

RSpec.describe Homebrew::Livecheck::LivecheckVersion do
  let(:formula) { instance_double(Formula) }
  let(:cask) { instance_double(Cask::Cask) }
  let(:resource) { instance_double(Resource) }

  before do
    # Case statements use #=== for case equality purposes
    allow(Formula).to receive(:===).and_call_original
    allow(Formula).to receive(:===).with(formula).and_return(true)
    allow(Cask::Cask).to receive(:===).and_call_original
    allow(Cask::Cask).to receive(:===).with(cask).and_return(true)
    allow(Resource).to receive(:===).and_call_original
    allow(Resource).to receive(:===).with(resource).and_return(true)
  end

  describe "::create" do
    test_each([
      ["1.1.6", ["1.1.6"]],
      ["2.19.0,1.8.0", ["2.19.0", "1.8.0"]],
      ["0.17.0,20210111183933,226", ["0.17.0", "20210111183933", "226"]],
    ]) do |version, cask_versions|
      it "preserves the formula version #{version}" do
        expect(described_class.create(formula, Version.new(version)).versions).to eq([version])
      end

      it "parses the cask version #{version}" do
        expect(described_class.create(cask, Version.new(version)).versions).to eq(cask_versions)
      end

      it "preserves the resource version #{version}" do
        expect(described_class.create(resource, Version.new(version)).versions).to eq([version])
      end
    end
  end

  describe "#<=>" do
    it "ranks a cask version with additional components above its prefix", :aggregate_failures do
      longer = described_class.create(cask, Version.new("1.0,2"))
      shorter = described_class.create(cask, Version.new("1.0"))

      expect(longer <=> shorter).to eq(1)
      expect(shorter <=> longer).to eq(-1)
    end
  end
end
