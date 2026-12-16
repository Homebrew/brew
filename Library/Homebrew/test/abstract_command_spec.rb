# typed: true
# frozen_string_literal: true

require "abstract_command"

RSpec.describe Homebrew::AbstractCommand do
  describe "subclasses" do
    before do
      test_cat = Class.new(Homebrew::AbstractCommand) do
        cmd_args do
          description "test"
          switch "--foo"
          flag "--bar="
        end
        def run; end
      end
      stub_const("TestCat", test_cat)
    end

    describe "parsing args" do
      it "parses valid args" do
        expect { TestCat.new(["--foo"]).run }.not_to raise_error
      end

      it "allows access to args" do
        expect(TestCat.new(["--bar", "baz"]).args).to have_attributes(bar: "baz")
      end

      it "raises on invalid args" do
        expect { TestCat.new(["--bat"]) }.to raise_error(OptionParser::InvalidOption)
      end
    end

    describe "command names" do
      it "has a default command name" do
        expect(TestCat.command_name).to eq("test-cat")
      end

      it "can lookup command" do
        allow(described_class).to receive(:subclasses).and_return([TestCat])

        expect(described_class.command("test-cat")).to be(TestCat)
      end

      it "removes -cmd suffix from command name" do
        require "dev-cmd/formula"
        expect(Homebrew::DevCmd::FormulaCmd.command_name).to eq("formula")
      end
    end

    describe "command names with an overridden command name" do
      let(:tac) do
        Class.new(Homebrew::AbstractCommand) do
          def self.command_name = "t-a-c"
          def run; end
        end
      end

      it "finds the command" do
        stub_const("Tac", tac)

        expect(described_class.command("t-a-c")).to be(Tac)
      end
    end
  end

  describe "command paths" do
    test_each(Dir[File.join(__dir__, "../{cmd,dev-cmd}/*.rb")]) do |file|
      it "matches the command name for #{File.basename(file)}" do
        filename = File.basename(file, ".rb")
        require(file)
        command = described_class.command(filename) || raise("No command found for #{filename}")
        expect(Pathname(file).dirname/"#{command.command_name}.rb").to exist
      end
    end
  end
end
