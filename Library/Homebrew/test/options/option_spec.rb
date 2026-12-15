# typed: true
# frozen_string_literal: true

require "options"

RSpec.describe Option do
  subject(:option) { described_class.new("foo") }

  describe "#description" do
    it "uses the supplied description" do
      expect(described_class.new("foo", "foo").description).to eq("foo")
    end
  end

  it "formats the flag and defaults to an empty description" do
    expect(option).to have_attributes(to_s: "--foo", description: be_empty, inspect: '#<Option: "--foo">')
  end

  describe "comparison" do
    let!(:foo) { described_class.new("foo") }

    specify "equality", :aggregate_failures do
      bar = described_class.new("bar")
      expect(option).to eq(foo)
      expect(option).not_to eq(bar)
      expect(option).to eql(foo)
      expect(option).not_to eql(bar)
    end
  end
end
