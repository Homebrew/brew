# typed: strict
# frozen_string_literal: true

require "cmd/postinstall"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Postinstall do
  sig { returns(Formula) }
  let(:test_formula) do
    instance_double(Formula, install_etc_var: nil, post_install_steps_defined?: true,
                                       post_install_defined?: false, to_s: "foo")
  end

  it_behaves_like "parseable arguments"

  it "runs a Formula's post-install steps", :aggregate_failures, :integration_test do
    setup_test_formula "testball", <<~RUBY, tab_attributes: { installed_on_request: true }
      def post_install
        (prefix/"postinstall-ran").write "yes"
      end
    RUBY

    expect { brew "postinstall", "testball", "HOMEBREW_TEST_GENERIC_OS" => "1" }
      .to output(/Postinstalling testball/).to_stdout
      .and output(/Sandbox unavailable: running post-install without sandboxing\./).to_stderr.and be_a_success
    expect(Formula["testball"].prefix/"postinstall-ran").to be_a_file
  end

  context "with post-install steps" do
    sig { returns(Homebrew::Cmd::Postinstall) }
    subject(:cmd) { described_class.new(["foo"]) }

    sig { returns(FormulaInstaller) }
    let(:installer) { instance_double(FormulaInstaller) }

    before { allow(cmd.args.named).to receive(:to_resolved_formulae).and_return([test_formula]) }

    it "runs them through `FormulaInstaller`", :aggregate_failures do
      options = { debug: false, quiet: false, verbose: false }
      expect(test_formula).not_to receive(:run_post_install_steps)
      expect(FormulaInstaller).to receive(:new).with(test_formula, **options).ordered.and_return(installer)
      expect(installer).to receive(:post_install).ordered
      cmd.run
    end

    it "warns instead when the Formula defines none", :aggregate_failures do
      allow(test_formula).to receive(:post_install_steps_defined?).and_return(false)
      expect(FormulaInstaller).not_to receive(:new)

      expect { cmd.run }
        .to output("Warning: foo: no `post_install` method was defined in the formula.\n").to_stderr
        .and output("==> Postinstalling foo\n").to_stdout
    end
  end
end
