# typed: true
# frozen_string_literal: true

require "abstract_command"
require "abstract_subcommand"

RSpec.describe Homebrew::AbstractSubcommand do
  describe "subclasses" do
    let(:nested_subcommand) do
      Class.new(Homebrew::AbstractSubcommand) do
        subcommand_args { named_args :none }
        def run; end
      end
    end

    before do
      subcommand = Class.new(Homebrew::AbstractSubcommand) do
        subcommand_args aliases: ["ts"], default: true do
          usage_banner <<~EOS
            `brew test`:
            Run the test subcommand.
          EOS
          switch "--foo"
          named_args :none
        end

        def run; end
      end
      stub_const("TestSubcommand", subcommand)
      stub_const("SubcommandTestCmd", Class.new(Homebrew::AbstractCommand))
    end

    it "defines parser metadata from subcommand_args", :aggregate_failures do
      parser = Homebrew::CLI::Parser.new(SubcommandTestCmd) do
        TestSubcommand.define(self)
      end

      subcommand = parser.subcommands.fetch(0)
      expect(subcommand.name).to eq("test")
      expect(subcommand.aliases).to eq(["ts"])
      expect(subcommand.default).to be(true)
      expect(parser.processed_options_for_subcommand("test").map(&:second)).to include("--foo")
    end

    it "allows access to args" do
      args = Homebrew::CLI::Args.new
      expect(TestSubcommand.new(args).args).to be_a(Homebrew::CLI::Args)
    end

    describe ".subcommands_for" do
      let(:other_subcommand) do
        Class.new(Homebrew::AbstractSubcommand) do
          subcommand_args { named_args :none }
          def run; end
        end
      end

      before do
        stub_const("SubcommandTestCmd::NestedSubcommand", nested_subcommand)
        stub_const("OtherSubcommandTestCmd", Class.new(Homebrew::AbstractCommand))

        stub_const("OtherSubcommandTestCmd::NestedSubcommand", other_subcommand)
      end

      it "finds subcommands nested under a command class", :aggregate_failures do
        expect(described_class.subcommands_for(SubcommandTestCmd)).to include(nested_subcommand)
        expect(described_class.subcommands_for(SubcommandTestCmd)).not_to include(other_subcommand)
      end

      it "sorts subcommands by name in descending order, whatever order they were defined in" do
        command = stub_const("OrderTestCmd", Class.new(Homebrew::AbstractCommand))
        %w[Second Third First].each do |name|
          stub_const("OrderTestCmd::#{name}Subcommand", Class.new(Homebrew::AbstractSubcommand))
        end

        expect(described_class.subcommands_for(command).map(&:subcommand_name)).to eq(%w[third second first])
      end
    end

    context "with a command class containing subcommands" do
      before do
        stub_const("SubcommandTestCmd::FirstSubcommand", Class.new(Homebrew::AbstractSubcommand) do
          subcommand_args { named_args :none }
          def run; end
        end)
        stub_const("SubcommandTestCmd::SecondSubcommand", Class.new(Homebrew::AbstractSubcommand) do
          subcommand_args { named_args :none }
          def run; end
        end)
      end

      it "defines all nested subcommands" do
        abstract_subcommand = described_class
        parser = Homebrew::CLI::Parser.new(SubcommandTestCmd) do
          abstract_subcommand.define_all(self, command: SubcommandTestCmd)
        end

        expect(parser.subcommand_names).to include("first", "second")
      end
    end

    it "finds its owning command, even when called on the subcommand subclass itself" do
      stub_const("SubcommandTestCmd::NestedSubcommand", nested_subcommand)
      allow(Homebrew::AbstractCommand).to receive(:subclasses).and_return([SubcommandTestCmd])

      expect(nested_subcommand.command).to be(SubcommandTestCmd)
    end

    it "builds a real module and memoizes it" do
      stub_const("SubcommandTestCmd::NestedSubcommand", nested_subcommand)

      args_module = nested_subcommand.args_module

      expect([args_module, nested_subcommand.args_module]).to match([be_a(Module), be(args_module)])
    end

    it "extends the parsed args with its module, so `is_a?` genuinely holds" do
      stub_const("SubcommandTestCmd::NestedSubcommand", nested_subcommand)

      args = Homebrew::CLI::Args.new
      wrapped_args = nested_subcommand.new(args).args

      expect(wrapped_args).to be_a(nested_subcommand.args_module).and be_a(Homebrew::CLI::Args)
    end
  end

  describe "#context and #targets" do
    let(:args) { Homebrew::CLI::Args.new }
    let(:subcommand_class) do
      Class.new(Homebrew::AbstractSubcommand) do
        subcommand_args { named_args :none }
        def run; end
      end
    end

    it "returns the context and targets it was given", :aggregate_failures do
      subcommand = subcommand_class.new(args, context: :context, targets: [:target])

      expect(subcommand.context).to eq(:context)
      expect(subcommand.targets).to eq([:target])
    end

    it "returns a false context and targets it was given", :aggregate_failures do
      subcommand = subcommand_class.new(args, context: false, targets: false)

      expect(subcommand.context).to be(false)
      expect(subcommand.targets).to be(false)
    end

    it "raises if it was not given a context" do
      expect { subcommand_class.new(args).context }.to raise_error(ArgumentError, /was not given a `context`/)
    end

    it "raises if it was not given targets" do
      expect { subcommand_class.new(args).targets }.to raise_error(ArgumentError, /was not given `targets`/)
    end
  end
end
