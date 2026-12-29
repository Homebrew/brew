# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/update-python-resources"
require "utils/pypi"

RSpec.describe Homebrew::DevCmd::UpdatePythonResources do
  it_behaves_like "parseable arguments"

  it "loads a Formula's Python resources", :integration_test do
    setup_test_formula "testball"

    expect do
      brew "update-python-resources", "--print-only", "--version=0.2",
           "--ignore-non-pypi-packages", "testball"
    end
      .to not_to_output.to_stderr
      .and be_a_success
  end

  describe "#run" do
    sig { params(tap_name: String).returns(Homebrew::DevCmd::UpdatePythonResources) }
    def command_for_formula_in(tap_name)
      foo = formula("foo", tap: Tap.fetch(tap_name), url: "https://brew.sh/foo-1.0.tar.gz")
      described_class.new(["--ignore-errors", "--ignore-main-package-cooldown", "foo"]).tap do |command|
        allow(command.args.named).to receive(:to_formulae).and_return([foo])
      end
    end

    before { allow(Utils::GemSetup).to receive(:install_bundler_gems!) }

    it "honours --ignore-errors and --ignore-main-package-cooldown for a third-party tap" do
      expect(PyPI).to receive(:update_python_resources!)
        .with(kind_of(Formula), hash_including(ignore_errors: true, ignore_main_package_cooldown: true))

      command_for_formula_in("third-party/tap").run
    end

    it "ignores --ignore-errors and --ignore-main-package-cooldown for an official tap" do
      expect(PyPI).to receive(:update_python_resources!)
        .with(kind_of(Formula), hash_including(ignore_errors: false, ignore_main_package_cooldown: false))

      command_for_formula_in("homebrew/core").run
    end
  end
end
