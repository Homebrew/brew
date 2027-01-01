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

    it "reads package metadata by default for new commands", :no_api do
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      write_test_file(CoreTap.instance.new_formula_path("demo"), <<~RUBY)
        class Demo < Formula
          url "https://example.org/demo-1.0.tar.gz"
        end
      RUBY
      TestCat.class_eval do
        def run
          Formulary.factory("demo")
        end
      end

      expect { TestCat.new([]).run }.not_to raise_error
    end

    it "restores the previous package context after a command fails", :aggregate_failures do
      TestCat.class_eval do
        def run
          raise "metadata only" if Context.current.metadata_only?
        end
      end

      expect { TestCat.new([]).run }.to raise_error("metadata only")
      expect(Context.current.metadata_only?).to be(false)
    end

    it "does not let actions override an outer metadata context", :aggregate_failures do
      require "cmd/install"
      install = Homebrew::Cmd::InstallCmd.new(["demo"])
      expect(install.metadata_only?).to be(false)
      Formulary.with_context(metadata_only: true) { expect(install.metadata_only?).to be(true) }
    end

    it "keeps livecheck constraints when previewing a version bump", :aggregate_failures do
      require "dev-cmd/bump-cask-pr"
      require "dev-cmd/bump-formula-pr"

      [Homebrew::DevCmd::BumpCaskPr, Homebrew::DevCmd::BumpFormulaPr].each do |command|
        preview = command.new(["--dry-run", "--version=1.2.3", "demo"])
        expect(preview.metadata_only?).to be(false)
        Formulary.with_context(metadata_only: true) { expect(preview.metadata_only?).to be(true) }
      end
    end

    it "uses the full loaders to preview API publication", :aggregate_failures do
      require "dev-cmd/generate-cask-api"
      require "dev-cmd/generate-formula-api"

      [Homebrew::DevCmd::GenerateCaskApi, Homebrew::DevCmd::GenerateFormulaApi].each do |command|
        preview = command.new(["--dry-run"])
        expect(preview.metadata_only?).to be(false)
        Formulary.with_context(metadata_only: true) { expect(preview.metadata_only?).to be(true) }
      end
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

      it "looks up an overridden command name" do
        tac = Class.new(Homebrew::AbstractCommand) do
          def self.command_name = "t-a-c"
          def run; end
        end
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
