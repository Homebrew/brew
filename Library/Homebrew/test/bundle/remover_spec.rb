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

    it "removes entries that Ruby parses as calls rather than lines that look like them" do
      brewfile.write(<<~RUBY)
        notes = <<~TEXT
          brew "foo"
        TEXT
        brew 'foo'
        brew "bar"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        notes = <<~TEXT
          brew "foo"
        TEXT
        brew "bar"
      RUBY
    end

    it "removes every line of entries that span multiple lines" do
      brewfile.write(<<~RUBY)
        brew "foo",
             postinstall: <<~SH
               echo foo
             SH
        brew "qux", postinstall: <<~`SH`
          echo qux
        SH
        tap "user/repository", trusted: {
          formula: "formula",
          casks:   ["cask"],
        }
        brew "baz"
      RUBY
      brewfile.rewind

      remover.remove("foo", "qux", "user/repository", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        brew "baz"
      RUBY
    end

    it "keeps entries after one that divides a local variable" do
      brewfile.write(<<~RUBY)
        value = 4
        brew "foo", postinstall: (value /2).to_s
        brew "bar"
        # /).to_s
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        value = 4
        brew "bar"
        # /).to_s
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
