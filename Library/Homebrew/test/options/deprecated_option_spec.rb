# typed: true
# frozen_string_literal: true

require "options"

RSpec.describe DeprecatedOption do
  subject(:option) { described_class.new("foo", "bar") }

  specify do
    expect(option).to have_attributes(old: "foo", old_flag: "--foo", current: "bar", current_flag: "--bar")
  end

  specify "equality", :aggregate_failures do
    foobar = described_class.new("foo", "bar")
    boofar = described_class.new("boo", "far")
    expect(foobar).to eq(option)
    expect(option).to eq(foobar)
    expect(boofar).not_to eq(option)
    expect(option).not_to eq(boofar)
    expect(option).not_to eq(Option.new("foo"))
  end
end
