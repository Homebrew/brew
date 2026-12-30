# typed: strict
# frozen_string_literal: true

require "cli/error"

RSpec.describe Homebrew::CLI::OptionConstraintError do
  it "says which options should be passed together" do
    expect(described_class.new("--foo", "--bar").message)
      .to eq "Invalid usage: `--foo` and `--bar` should be passed together."
  end
end
