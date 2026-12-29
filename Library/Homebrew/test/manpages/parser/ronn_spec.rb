# typed: strict
# frozen_string_literal: true

require "kramdown"
require "manpages/parser/ronn"

RSpec.describe Homebrew::Manpages::Parser::Ronn do
  # Describes each inline element of the first paragraph as `type` or `type:value`.
  sig { params(markup: String).returns(T::Array[String]) }
  def inline_elements(markup)
    root, = described_class.parse(markup)
    root.children.fetch(0).children.map { |element| [element.type, element.value].compact.join(":") }
  end

  it "parses HTML-like tags as variables" do
    expect(inline_elements("Install <formula>|<cask>."))
      .to eq(["text:Install ", "variable:formula", "text:|", "variable:cask", "text:."])
  end

  it "parses <br> and the newline after it as a line break" do
    expect(inline_elements("`brew` `--version`<br>\n`brew` <command>"))
      .to eq(["codespan:brew", "text: ", "codespan:--version", "br", "codespan:brew", "text: ", "variable:command"])
  end

  it "keeps double hyphens rather than converting them to dashes" do
    expect(inline_elements("Open a session -- with IRB.")).to eq(["text:Open a session -- with IRB."])
  end

  it "parses table-like and HTML-like blocks as paragraphs" do
    root, = described_class.parse("| not | a table |\n\n<div>not HTML</div>")

    expect(root.children.map(&:type)).to eq([:p, :blank, :p])
  end
end
