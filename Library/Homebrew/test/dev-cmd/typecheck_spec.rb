# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/typecheck"

RSpec.describe Homebrew::DevCmd::Typecheck do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "typecheck"

  describe "#trim_rubocop_rbi" do
    let(:rbi_file) { Pathname.new("#{TEST_FIXTURE_DIR}/rubocop@x.x.x.rbi") }

    let(:typecheck) { described_class.new([]) }

    let(:old_content) { rbi_file.read }

    before do
      allow(Dir).to receive(:glob).and_return([rbi_file.to_s])

      old_content
    end

    after { rbi_file.write(old_content) }

    it "trims RuboCop RBI file to only include allowlisted classes", :aggregate_failures do
      typecheck.trim_rubocop_rbi(path: rbi_file.to_s)
      new_content = rbi_file.read
      expect(new_content).to include("RuboCop::Config", "RuboCop::Cop::Base", "Parser::Source", "VERSION",
                                     "SOME_CONSTANT")
      expect(new_content).not_to include("SomeUnusedCop", "UnusedModule", "CompletelyUnrelated")
    end
  end

  describe ".watchmanconfig" do
    let(:repository) { HOMEBREW_LIBRARY_PATH/"../.." }
    let(:ignored_dirs) { JSON.parse((repository/".watchmanconfig").read).fetch("ignore_dirs") }

    it "lists every checked-in directory that is not typechecked" do
      typechecked_dirs = %w[Library Library/Homebrew .github .github/scripts]
      checked_in_dirs = Utils.safe_popen_read("git", "-C", repository, "ls-tree", "-d", "--name-only", "HEAD",
                                              "./", "Library/", ".github/").lines(chomp: true)

      expect(checked_in_dirs - typechecked_dirs - ignored_dirs).to be_empty
    end

    it "does not hide taps from their Watchman clients" do
      expect(ignored_dirs).not_to include("Library/Taps")
    end
  end

  describe "#run" do
    subject(:typecheck) { described_class.new(args) }

    let(:args) { [] }
    let(:invoked_arguments) { T.let([], T::Array[String]) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(typecheck).to receive(:system) do |*arguments|
        invoked_arguments.replace(arguments)
        true
      end
    end

    it "passes .github/scripts as a second --dir" do
      typecheck.run

      expect(invoked_arguments).to include("../../.github/scripts")
    end

    context "with --lsp" do
      let(:args) { ["--lsp"] }

      it "does not pass a second --dir for .github/scripts" do
        typecheck.run

        expect(invoked_arguments).not_to include("../../.github/scripts")
      end

      it "uses the repository root as its input directory" do
        typecheck.run

        expect(invoked_arguments).to include("--dir", "../..")
      end

      it "anchors config ignores to the repository root" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore=/Library/Homebrew/vendor/bundle")
      end

      it "ignores the directories listed in .watchmanconfig" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore", "/Cellar")
      end

      it "ignores taps" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore", "/Library/Taps")
      end
    end

    context "with --fix" do
      let(:args) { ["--fix"] }

      it "autocorrects with the original parser" do
        typecheck.run

        expect(invoked_arguments).to include("--parser", "original")
      end
    end
  end
end
