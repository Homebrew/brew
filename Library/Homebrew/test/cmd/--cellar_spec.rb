# typed: strict
# frozen_string_literal: true

require "cmd/--cellar"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Cellar do
  it_behaves_like "parseable arguments"

  sig { params(expected: T.any(String, Regexp), name: T.nilable(String)).void }
  def expect_cellar_path(expected, name = nil)
    env = {}
    if name
      env["HOMEBREW_BREW_SH"] = test_prefix_brew_sh
    end
    expect { brew_sh "--cellar", *Array(name), env }
      .to output(expected).to_stdout.and not_to_output.to_stderr.and be_a_success
  end

  it "prints Homebrew's Cellar and a Formula's Cellar", :aggregate_failures, :integration_test do
    setup_test_formula "testball"
    expect_cellar_path("#{ENV.fetch("HOMEBREW_CELLAR")}\n")
    expect_cellar_path(%r{/Cellar/testball\n}, "testball")
  end

  it "prints the Cellar for a Formula" do
    cmd = described_class.new(["testball"])
    allow(cmd.args.named).to receive(:to_resolved_formulae)
      .and_return([instance_double(Formula, rack: HOMEBREW_CELLAR/"testball")])

    expect { cmd.run }.to output(%r{#{HOMEBREW_CELLAR}/testball}o).to_stdout.and not_to_output.to_stderr
  end
end
