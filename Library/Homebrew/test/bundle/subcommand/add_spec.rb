# typed: strict
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/add"
require "cmd/bundle"

RSpec.describe Homebrew::Cmd::Bundle::AddSubcommand do
  sig { params(no_type_args: T::Boolean, options: T::Boolean).void }
  def add_hello(no_type_args: true, **options)
    described_class.new(args_for_subcommand(:add, "hello", **options),
                        context: bundle_subcommand_context(:add, no_type_args:)).run
  end

  it "adds formulae when no entry type is selected" do
    expect(Homebrew::Bundle::Adder).to receive(:add)
      .with("hello", type: :brew, global: false, file: nil, describe: true)
    add_hello
  end

  it "does not support Mac App Store entries" do
    expect { add_hello(no_type_args: false, mas?: true) }
      .to raise_error(UsageError, /`add` does not support `--mas`\./)
  end

  it "does not support extensions that cannot add entries" do
    expect { add_hello(no_type_args: false, winget?: true) }
      .to raise_error(UsageError, /`add` does not support `--winget`\./)
  end
end
