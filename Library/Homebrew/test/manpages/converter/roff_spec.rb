# typed: strict
# frozen_string_literal: true

require "kramdown"
require "manpages/parser/ronn"
require "manpages/converter/roff"

RSpec.describe Homebrew::Manpages::Converter::Roff do
  sig { params(markup: String).returns(String) }
  def convert(markup)
    root, = Homebrew::Manpages::Parser::Ronn.parse(markup)
    roff, = described_class.convert(root)
    roff
  end

  it "adds the date and Homebrew to the title header" do
    allow(Date).to receive(:today).and_return(Date.new(2024, 2, 1))

    expect(convert("brew(1) -- The Missing Package Manager\n===\n"))
      .to include(".TH \"BREW\" \"1\" \"February 2024\" \"Homebrew\"\n")
  end

  it "renders second-level headers as sections" do
    expect(convert("## SYNOPSIS\n")).to include(".SH \"SYNOPSIS\"\n")
  end

  it "renders deeper headers as subsections without bold arguments" do
    expect(convert("### `install` \\[<options>\\] <formula>\n"))
      .to include(".SS \"\\fBinstall\\fP \\fR[\\fIoptions\\fP] \\fIformula\\fP\"\n")
  end

  it "renders internal links as italic text" do
    expect(convert("See [ESSENTIAL COMMANDS](#essential-commands).\n"))
      .to include("See \\fIESSENTIAL COMMANDS\\fP\\&\\.\n")
  end

  it "keeps text directly after an external link on the same line" do
    expect(convert("See [the documentation](https://docs.brew.sh).\n"))
      .to include(".UR https://docs\\.brew\\.sh\nthe documentation\n.UE \\&\\.\n")
  end

  it "starts a new line after an external link followed by a space" do
    expect(convert("See [the documentation](https://docs.brew.sh) first.\n"))
      .to include(".UR https://docs\\.brew\\.sh\nthe documentation\n.UE\nfirst\\.\n")
  end
end
