# typed: strict
# frozen_string_literal: true

require "cmd/casks"

RSpec.describe "brew casks", type: :system do
  it "prints all installed Casks", :integration_test, :test_prefix_taps do
    expect { brew_sh "casks" }
      .to be_a_success
      .and not_to_output.to_stderr
  end

  it "prints the sorted full names and tokens of all casks" do
    allow(Cask::Cask).to receive(:all).and_return([
      instance_double(Cask::Cask, full_name: "user/repo/tapped", token: "tapped"),
      instance_double(Cask::Cask, full_name: "core", token: "core"),
    ])

    expect { Homebrew::Cmd::Casks.new([]).run }.to output("core\ntapped\nuser/repo/tapped\n").to_stdout
  end
end
