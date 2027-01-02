# typed: strict
# frozen_string_literal: true

require "cmd/adoptable-casks"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::AdoptableCasks do
  it_behaves_like "parseable arguments"

  it "prints nothing for an empty applications directory", :integration_test do
    expect { brew "adoptable-casks", "HOMEBREW_CASK_OPTS" => "--appdir=#{mktmpdir}" }
      .to not_to_output.to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  it "prints the sorted full names of adoptable casks" do
    allow(Cask::Cask).to receive(:adoptable).and_return([
      instance_double(Cask::Cask, full_name: "user/repo/tapped"),
      instance_double(Cask::Cask, full_name: "core"),
    ])

    expect { described_class.new([]).run }.to output("core\nuser/repo/tapped\n").to_stdout
  end
end
