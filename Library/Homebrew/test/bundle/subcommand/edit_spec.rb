# typed: strict
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/edit"
require "cmd/bundle"

RSpec.describe Homebrew::Cmd::Bundle::EditSubcommand do
  it "opens the selected Brewfile in the editor" do
    brewfile = mktmpdir/"Brewfile"

    expect(Utils::Editor).to receive(:open).with(brewfile)
    described_class.new(args_for_subcommand(:edit),
                        context: bundle_subcommand_context(:edit, file: brewfile.to_s)).run
  end
end
