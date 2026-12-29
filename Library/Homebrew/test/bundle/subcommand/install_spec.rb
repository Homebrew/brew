# typed: strict
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/install"
require "cmd/bundle"

RSpec.describe Homebrew::Cmd::Bundle::InstallSubcommand do
  it "warns that `--jobs` is ignored and still installs", :aggregate_failures do
    ENV.delete("HOMEBREW_BUNDLE_INSTALL_CLEANUP")
    allow(Homebrew::Bundle::Brewfile).to receive(:read).and_return(Homebrew::Bundle::Dsl.new(StringIO.new("")))
    install = described_class.new(args_for_subcommand(:install, jobs: "4", force_cleanup?: false),
                                  context: bundle_subcommand_context(:install))

    expect(Homebrew::Bundle::Installer).to receive(:install!).and_return(true)
    expect { install.run }
      .to output("Warning: `--jobs` is ignored: installations use package managers' native batching.\n").to_stderr
  end
end
