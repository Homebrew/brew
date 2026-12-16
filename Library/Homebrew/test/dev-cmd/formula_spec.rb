# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/formula"

RSpec.describe Homebrew::DevCmd::FormulaCmd do
  it_behaves_like "parseable arguments"

  context "with an installed formula file" do
    sig { returns(Pathname) }
    let(:formula_file) do
      formula_file = Formulary.find_formula_in_tap("testball", CoreTap.instance)
      formula_file.dirname.mkpath
      formula_file.write ""
      formula_file
    end

    it "prints the formula's path", :integration_test do
      expect { brew "formula", "testball" }
        .to output("#{formula_file}\n").to_stdout
        .and not_to_output.to_stderr.and be_a_success
    end
  end
end
