# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/remover"

RSpec.describe Homebrew::Bundle::Remover do
  subject(:remover) { described_class }

  let(:name) { "foo" }

  before { allow(Formulary).to receive(:factory).with(name).and_raise(FormulaUnavailableError.new(name)) }

  it "raises no errors when requested" do
    expect { remover.possible_names(name, raise_error: false) }.not_to raise_error
  end

  describe ".remove" do
    let(:brewfile) { Tempfile.new("Brewfile") }

    after { brewfile.close! }

    it "removes matching entries without deleting comments or matching arguments" do
      brewfile.write(<<~RUBY)
        # brew "foo"
        brew "foo"
          brew("foo")
        brew "bar", args: ["with", "foo"]
        brew "baz"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        # brew "foo"
        brew "bar", args: ["with", "foo"]
        brew "baz"
      RUBY
    end

    it "only removes entries matching the specified type" do
      brewfile.write(<<~RUBY)
        # cask "foo"
        brew "foo"
        cask "foo"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :cask, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        # cask "foo"
        brew "foo"
      RUBY
    end
  end
end
