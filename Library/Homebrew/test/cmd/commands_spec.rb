# typed: strict
# frozen_string_literal: true

require "cmd/commands"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::CommandsCmd do
  it_behaves_like "parseable arguments"

  it "prints a list of all available commands", :integration_test do
    expect { brew "commands" }
      .to output(/Built-in commands/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  it "lists only command names with --quiet" do
    expect { described_class.new(["--quiet"]).run }
      .to output(a_string_including("\ninstall\n").and(exclude("Built-in commands", "\nls\n"))).to_stdout
  end

  it "includes aliases of internal commands with --include-aliases" do
    expect { described_class.new(["--quiet", "--include-aliases"]).run }.to output(/^ls$/).to_stdout
  end
end
