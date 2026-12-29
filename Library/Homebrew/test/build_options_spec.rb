# typed: true
# frozen_string_literal: true

require "build_options"
require "options"

RSpec.describe BuildOptions do
  subject(:build_options) { described_class.new(args, opts) }

  let(:args) { Options.create(%w[--with-foo --with-bar --without-qux]) }
  let(:opts) { Options.create(%w[--with-foo --with-bar --without-baz --without-qux]) }

  alias_matcher :be_built_with, :be_with
  alias_matcher :be_built_without, :be_without

  test_each(%w[foo bar baz]) do |option|
    it "builds with #{option}" do
      expect(build_options).to be_built_with(option)
    end
  end

  test_each(%w[qux xyz]) do |option|
    it "builds without #{option}" do
      expect(build_options).to be_built_without(option)
    end
  end

  it "is a HEAD rather than a stable build only when `--HEAD` is given" do
    head_build_options = described_class.new(Options.create(%w[--HEAD]), opts)

    expect([build_options, head_build_options].map { [it.head?, it.stable?] }).to eq([[false, true], [true, false]])
  end

  it "distinguishes used and unused options" do
    expect(build_options).to have_attributes(
      used_options:   include("--with-foo", "--with-bar"),
      unused_options: include("--without-baz"),
    )
  end
end
