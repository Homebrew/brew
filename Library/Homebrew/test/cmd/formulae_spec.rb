# typed: strict
# frozen_string_literal: true

require "cmd/formulae"

RSpec.describe "brew formulae", type: :system do
  it "prints all installed Formulae", :integration_test, :test_prefix_taps do
    expect { brew_sh "formulae" }
      .to be_a_success
      .and not_to_output.to_stderr
  end

  it "prints the sorted full names and names of all formulae" do
    allow(Formula).to receive(:all).and_return([
      instance_double(Formula, full_name: "user/repo/tapped", name: "tapped"),
      instance_double(Formula, full_name: "core", name: "core"),
    ])

    expect { Homebrew::Cmd::Formulae.new([]).run }.to output("core\ntapped\nuser/repo/tapped\n").to_stdout
  end
end
