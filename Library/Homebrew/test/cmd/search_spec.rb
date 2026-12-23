# typed: true
# frozen_string_literal: true

require "cmd/search"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::SearchCmd do
  it_behaves_like "parseable arguments"

  it "finds formula in search", :integration_test, :no_api do
    setup_test_formula "testball"

    expect { brew "search", "testball" }
      .to output(/testball/).to_stdout
      .and be_a_success
  end

  it "shows missing cask descriptions in description searches" do
    expect(Homebrew::Search).to receive(:search_descriptions)
      .with("testball", anything, show_missing: true)

    described_class.new(["--desc", "testball"]).run
  end

  context "with a misspelt name that a core formula and packages in untrusted taps resemble" do
    before do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      allow(Tty).to receive(:width).and_return(80)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
      allow(Formula).to receive_messages(full_names:       %w[testball foo/bar/testball foo/baz/testball],
                                         alias_full_names: [])
      allow(Formulary).to receive(:factory).and_raise(Homebrew::UntrustedTapError)
      allow(Formulary).to receive(:factory).with("testball")
                                           .and_return(formula("testball", url: "https://brew.sh/testball-1.0.tar.gz"))
      allow(Tap).to receive(:flat_map).and_return(["foo/bar/testbelt"])
      allow(Cask::CaskLoader).to receive(:load).with("foo/bar/testbelt").and_raise(Homebrew::UntrustedTapError)
    end

    it "lists each by full name, formulae first" do
      expect { described_class.new(["testbell"]).run }.to output(<<~EOS).to_stdout
        ==> Formulae
        testball                   foo/bar/testball           foo/baz/testball

        ==> Casks
        foo/bar/testbelt
      EOS
    end
  end

  describe "::print_missing_formula_help" do
    let(:search_cmd) { described_class.new([""]) }

    context "when $stdout is not a TTY" do
      before { allow_any_instance_of(StringIO).to receive(:tty?).and_return(false) }

      it "skips" do
        expect { search_cmd.print_missing_formula_help("formula", false) }
          .not_to output.to_stdout
      end
    end

    context "when $stdout is a TTY" do
      before { allow_any_instance_of(StringIO).to receive(:tty?).and_return(true) }

      it "skips a regex query" do
        expect { search_cmd.print_missing_formula_help("/formula/", false) }
          .not_to output.to_stdout
      end

      it "skips if there is not a reason" do
        allow(Homebrew::MissingFormula).to receive(:reason).and_return(nil)
        expect { search_cmd.print_missing_formula_help("formula", false) }
          .not_to output.to_stdout
      end

      it "prints additional output if `found_matches` is true" do
        allow(Homebrew::MissingFormula).to receive(:reason).and_return("Reason")
        expect { search_cmd.print_missing_formula_help("formula", true) }
          .to output("\nIf you meant \"formula\" specifically:\nReason\n").to_stdout
      end

      it "only prints reason if `found_matches` is false" do
        allow(Homebrew::MissingFormula).to receive(:reason).and_return("Reason")
        expect { search_cmd.print_missing_formula_help("formula", false) }
          .to output("Reason\n").to_stdout
      end
    end
  end
end
