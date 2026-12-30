# typed: strict
# frozen_string_literal: true

require "rubocops/shell_command_stub"

RSpec.describe RuboCop::Cop::Homebrew::ShellCommandStub, :config do
  sig { returns(Pathname) }
  let(:stub_path) { mktmpdir/"foo.rb" }

  it "reports an offense when the stub has no `.sh` counterpart" do
    expect_offense(<<~RUBY, stub_path.to_s)
      class Foo < AbstractCommand
        include ShellCommand
        ^^^^^^^^^^^^^^^^^^^^ Shell command stubs must have a `.sh` counterpart.
      end
    RUBY
  end

  it "reports no offenses when the stub has a `.sh` counterpart" do
    stub_path.sub_ext(".sh").write("homebrew-foo() { :; }\n")

    expect_no_offenses(<<~RUBY, stub_path.to_s)
      class Foo < AbstractCommand
        include ShellCommand
      end
    RUBY
  end

  it "reports no offenses when another module is included" do
    expect_no_offenses(<<~RUBY, stub_path.to_s)
      class Foo < AbstractCommand
        include Comparable
      end
    RUBY
  end
end
