# typed: strict
# frozen_string_literal: true

require "cli/named_args"
require "cmd/shared_examples/args_parse"
require "cmd/uses"
require "fileutils"

RSpec.describe Homebrew::Cmd::Uses do
  include FileUtils

  it_behaves_like "parseable arguments"

  it "finds Formulae that use a given Formula", :integration_test, :no_api do
    setup_test_formula "foo"
    setup_test_formula "bar"

    expect { brew "uses", "foo" }
      .to output("bar\n").to_stdout
      .and not_to_output.to_stderr.and be_a_success
  end

  it "evaluates all trusted formulae", :aggregate_failures do
    used_formula = instance_double(Formula, full_name: "foo")
    cmd = described_class.new(["--formula", "foo"])

    allow(cmd.args.named).to receive(:to_formulae).and_return([used_formula])
    expect(Formula).to receive(:all).and_return([])

    expect { cmd.run }.to not_to_output.to_stderr
  end

  context "when core formulae come from the API" do
    sig { returns(Homebrew::Cmd::Uses) }
    let(:cmd) { described_class.new(["--formula", "foo"]) }

    before do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      allow(Homebrew::API::Internal).to receive_messages(formula_aliases: {}, formula_renames: {})
      allow(Formula).to receive(:core_names).and_return(%w[bar baz foo])
    end

    it "loads only the formulae whose API data names the used formula" do
      cmd = described_class.new(["--formula", "foo"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "foo", full_name: "foo")])
      allow(Homebrew::API::Internal).to receive(:formula_names_including)
        .with(["\"foo\"", "/foo\""])
        .and_return(["bar"])

      expect(Formula).to receive(:all).with(core_names: ["bar"]).and_return([])
      cmd.run
    end

    it "loads only formulae that name the used formula when including build dependencies" do
      cmd = described_class.new(["--formula", "--include-build", "foo"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "foo", full_name: "foo")])
      allow(Homebrew::API::Internal).to receive(:formula_names_including)
        .with(["\"foo\"", "/foo\""])
        .and_return(["bar"])

      expect(Formula).to receive(:all).with(core_names: ["bar"]).and_return([])
      cmd.run
    end

    context "with recursive dependencies" do
      sig { returns(Homebrew::Cmd::Uses) }
      let(:cmd) { described_class.new(["--recursive", "foo"]) }

      before do
        allow(CoreCaskTap.instance).to receive_messages(installed?: false, cask_tokens: %w[app other])
        allow(cmd.args.named).to receive(:to_formulae)
          .and_return([instance_double(Formula, name: "foo", full_name: "foo")])
        allow(Homebrew::API::Internal).to receive_messages(
          formula_aliases: { "foo@1" => "foo" },
          formula_renames: { "oldbar" => "bar" },
          formula_hashes:  {
            "foo"       => {},
            "bar"       => { "stable_dependencies" => ["other", { "foo@1" => ":recommended" }] },
            "baz"       => { "stable_uses_from_macos" => [["homebrew/core/oldbar"]] },
            "head"      => { "head_dependencies" => ["baz"] },
            "unrelated" => { "desc" => "foo", "stable_dependencies" => ["other", { "foo" => ":build" }] },
            "tested"    => { "stable_dependencies" => [{ "foo" => ":test" }] },
          },
          cask_hashes:     {
            "app"       => { "depends_on_args" => { ":formula" => ["foo", "baz"] } },
            "localised" => { "language_variations" => [
              { ":overrides" => { "depends_on_args" => { ":formula" => ["bar"] } } },
            ] },
            "other"     => { "depends_on_args" => { ":macos" => ":any" } },
          },
        )
      end

      it "loads only packages that lead to the used formula", :aggregate_failures do
        expect(Formula).to receive(:all).with(core_names: %w[bar baz head]).and_return([])
        expect(Cask::Cask).to receive(:all).with(core_tokens: %w[app localised]).and_return([])
        cmd.run
      end

      it "also loads packages that need the used formula to build when included" do
        cmd = described_class.new(["--recursive", "--formula", "--include-build", "foo"])
        allow(cmd.args.named).to receive(:to_formulae)
          .and_return([instance_double(Formula, name: "foo", full_name: "foo")])

        expect(Formula).to receive(:all).with(core_names: %w[bar unrelated baz head]).and_return([])
        cmd.run
      end

      it "also loads packages that need the used formula to test when included" do
        cmd = described_class.new(["--recursive", "--formula", "--include-test", "foo"])
        allow(cmd.args.named).to receive(:to_formulae)
          .and_return([instance_double(Formula, name: "foo", full_name: "foo")])

        expect(Formula).to receive(:all).with(core_names: %w[bar tested baz head]).and_return([])
        cmd.run
      end

      it "loads every core formula when a dependent can be an implicit dependency", :aggregate_failures do
        allow(DependencyCollector).to receive(:new)
          .and_return(instance_double(DependencyCollector, implicit_dependency_names: Set["baz"]))

        expect(Formula).to receive(:all).with(core_names: %w[bar baz foo]).and_return([])
        expect(Cask::Cask).to receive(:all).with(core_tokens: %w[app other]).and_return([])
        cmd.run
      end
    end

    it "loads every core formula when including build dependencies that downloads can need" do
      cmd = described_class.new(["--formula", "--include-build", "lzip"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "lzip", full_name: "lzip")])

      expect(Formula).to receive(:all).with(core_names: %w[bar baz foo]).and_return([])
      cmd.run
    end

    it "loads every core formula when including test dependencies that downloads can need" do
      cmd = described_class.new(["--formula", "--include-test", "lzip"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "lzip", full_name: "lzip")])

      expect(Formula).to receive(:all).with(core_names: %w[bar baz foo]).and_return([])
      cmd.run
    end

    it "loads every core formula when the used formula can be an implicit dependency" do
      cmd = described_class.new(["--formula", "foo"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "foo", full_name: "foo")])
      allow(DependencyCollector).to receive(:new)
        .and_return(instance_double(DependencyCollector, implicit_dependency_names: Set["foo"]))

      expect(Formula).to receive(:all).with(core_names: %w[bar baz foo]).and_return([])
      cmd.run
    end
  end

  context "with an unavailable formula" do
    sig { returns(Homebrew::Cmd::Uses) }
    let(:cmd) { described_class.new(%w[foo --include-optional --recursive]) }

    before do
      allow(cmd.args.named).to receive(:to_formulae).and_raise(FormulaUnavailableError, "foo")
      allow(cmd).to receive(:intersection_of_dependents)
        .and_return([
          instance_double(Formula, full_name: "bar"),
          instance_double(Formula, full_name: "optional"),
        ])

      allow(Homebrew::Trust).to receive(:trusted?).and_return(true)
    end

    it "handles unavailable formula" do
      expect { cmd.run }
        .to output(/^(?:bar\noptional|optional\nbar)$/).to_stdout
        .and output(/Error: Missing formulae should not have dependents!\n/).to_stderr
        .and raise_error SystemExit
    end
  end
end
