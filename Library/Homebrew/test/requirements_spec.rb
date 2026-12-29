# typed: true
# frozen_string_literal: true

require "requirements"

RSpec.describe Requirements do
  subject(:requirements) { described_class.new }

  describe "#<<" do
    it "returns itself" do
      expect(requirements << Class.new(Requirement).new).to be(requirements)
    end

    it "merges duplicate requirements" do
      klass = Class.new(Requirement)
      requirements << klass.new << klass.new
      expect(requirements.count).to eq(1)
    end

    context "with comparable requirements" do
      let(:ordered_by_tags) do
        Class.new(Requirement) do
          include Comparable

          def <=>(other)
            T.bind(self, Requirement)
            tags <=> other.tags
          end
        end
      end

      it "keeps a greater requirement that is already present" do
        requirements << ordered_by_tags.new(["2"]) << ordered_by_tags.new(["1"])
        expect(requirements.map(&:tags)).to eq([["2"]])
      end

      it "replaces a lesser requirement that is already present" do
        requirements << ordered_by_tags.new(["1"]) << ordered_by_tags.new(["2"])
        expect(requirements.map(&:tags)).to eq([["2"]])
      end
    end
  end

  describe "#inspect" do
    it "lists the requirements" do
      requirement = Class.new(Requirement).new
      expect((requirements << requirement).inspect).to eq("#<Requirements: {#{requirement}}>")
    end
  end
end
