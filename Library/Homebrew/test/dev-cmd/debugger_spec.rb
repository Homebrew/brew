# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/debugger"

RSpec.describe Homebrew::DevCmd::Debugger do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "debugger"

  describe "#run" do
    it "requires portable Ruby" do
      stub_const("HOMEBREW_USING_PORTABLE_RUBY", false)

      expect { described_class.new(["list"]).run }
        .to raise_error(UsageError, /Debugger is only supported with portable Ruby!/)
    end

    context "with portable Ruby" do
      # The arguments of the Ruby process the command started and the debugger settings in its environment.
      sig { params(arguments: T::Array[String]).returns([T::Array[String], T::Hash[String, T.nilable(String)]]) }
      def debugged_command_and_settings(arguments)
        command = described_class.new(arguments)
        ruby_args = T.let([], T::Array[String])
        settings = T.let({}, T::Hash[String, T.nilable(String)])
        allow(command).to receive(:system) do |*args|
          ruby_args = args.map(&:to_s)
          settings = ENV.to_h.slice("RUBY_DEBUG_FORK_MODE", "RUBY_DEBUG_NONSTOP")
        end
        command.run
        [ruby_args, settings]
      end

      sig { returns(String) }
      def brew_rb = Utils::Path.resolved_path(HOMEBREW_LIBRARY_PATH/"brew.rb").to_s

      before { stub_const("HOMEBREW_USING_PORTABLE_RUBY", true) }

      it "rejects commands that are not implemented in Ruby" do
        expect { described_class.new(["not-a-command"]).run }
          .to raise_error(UsageError, /`not-a-command` is not a valid Ruby command!/)
      end

      it "runs the command with its arguments under the debugger without stopping at startup",
         :aggregate_failures do
        ruby_args, settings = debugged_command_and_settings(["--", "list", "--formula"])

        expect(ruby_args.first(HOMEBREW_RUBY_EXEC_ARGS.length)).to eq(HOMEBREW_RUBY_EXEC_ARGS.map(&:to_s))
        expect(ruby_args.last(4)).to eq(["-rdebug/start", brew_rb, "list", "--formula"])
        expect(settings).to eq("RUBY_DEBUG_FORK_MODE" => "parent", "RUBY_DEBUG_NONSTOP" => "1")
      end

      it "starts remote debugging with `--open`" do
        ruby_args, = debugged_command_and_settings(["--open", "list"])

        expect(ruby_args.last(3)).to eq(["-rdebug/open", brew_rb, "list"])
      end

      it "stops at startup when `$HOMEBREW_RDBG` is set" do
        ENV["HOMEBREW_RDBG"] = "1"
        _, settings = debugged_command_and_settings(["list"])

        expect(settings).to eq("RUBY_DEBUG_FORK_MODE" => "parent")
      end
    end
  end
end
