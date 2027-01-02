# typed: strict
# frozen_string_literal: true

require "cmd/--repository"
require "dev-cmd/rubocop"

RSpec.describe Homebrew::ShellCommand do
  it "refuses to run and points to the shell implementation of a command" do
    expect { Homebrew::Cmd::Repository.new([]).run }
      .to raise_error(StandardError, "This command is just here for completions generation. " \
                                     "It's actually defined in `cmd/--repository.sh` instead.")
  end

  it "refuses to run and points to the shell implementation of a developer command" do
    expect { Homebrew::DevCmd::Rubocop.new([]).run }
      .to raise_error(StandardError, "This command is just here for completions generation. " \
                                     "It's actually defined in `dev-cmd/rubocop.sh` instead.")
  end
end
