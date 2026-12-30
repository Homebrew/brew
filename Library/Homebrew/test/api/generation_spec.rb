# typed: strict
# frozen_string_literal: true

require "dev-cmd/generate-cask-api"

RSpec.describe Homebrew::API::Generation do
  it "names the cask whose data could not be generated before failing" do
    allow(CoreCaskTap).to receive(:instance).and_return(
      instance_double(CoreCaskTap, installed?: true, name: "homebrew/cask",
                                  cask_files: [Pathname("broken.rb")], tap_migrations: {}),
    )
    allow(Cask::Cask).to receive(:generating_hash!)
    allow(Cask::CaskLoader).to receive(:from_path).and_raise(Cask::CaskUnreadableError.new("broken", "bad syntax"))

    expect { Homebrew::DevCmd::GenerateCaskApi.new(["--dry-run"]).run }
      .to raise_error(Cask::CaskUnreadableError, /bad syntax/)
      .and output("Error: Error while generating data for cask 'broken'.\n").to_stderr
  end
end
