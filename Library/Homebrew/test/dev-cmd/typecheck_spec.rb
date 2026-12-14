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

    before do
      allow(Dir).to receive(:glob).and_return([rbi_file.to_s])
    end

    it "trims RuboCop RBI file to only include allowlisted classes", :aggregate_failures do
      old_content = rbi_file.read

      typecheck.trim_rubocop_rbi(path: rbi_file.to_s)

      new_content = rbi_file.read

      expect(new_content).to include("RuboCop::Config")
      expect(new_content).to include("RuboCop::Cop::Base")
      expect(new_content).to include("Parser::Source")
      expect(new_content).to include("VERSION")
      expect(new_content).to include("SOME_CONSTANT")
      expect(new_content).not_to include("SomeUnusedCop")
      expect(new_content).not_to include("UnusedModule")
      expect(new_content).not_to include("CompletelyUnrelated")

      rbi_file.write(old_content)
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

      it "ignores the spec that needs .github/scripts" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore", "stale_lead_maintainer_pr_approval_spec.rb")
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
