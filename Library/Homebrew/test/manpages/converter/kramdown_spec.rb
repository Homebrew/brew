# typed: strict
# frozen_string_literal: true

require "kramdown"
require "manpages/parser/ronn"
require "manpages/converter/kramdown"

RSpec.describe Homebrew::Manpages::Converter::Kramdown do
  sig { params(markup: String).returns(String) }
  def convert(markup)
    root, = Homebrew::Manpages::Parser::Ronn.parse(markup)
    markdown, = described_class.convert(root)
    markdown
  end

  it "renders variables as emphasised code" do
    expect(convert("Install <formula>.")).to eq("Install *`formula`*.\n\n")
  end

  it "renders a link whose text is its URL as an autolink" do
    expect(convert("See <https://docs.brew.sh>.")).to eq("See <https://docs.brew.sh>.\n\n")
  end

  it "keeps the text of other links" do
    expect(convert("See [the documentation](https://docs.brew.sh)."))
      .to eq("See [the documentation][1].\n\n\n\n[1]: https://docs.brew.sh\n")
  end

  it "wraps lines at 80 characters" do
    first_line = Array.new(16, "word").join(" ")
    second_line = "word word word word"

    expect(convert("#{first_line} #{second_line}")).to eq("#{first_line}\n#{second_line}\n\n")
  end
end
