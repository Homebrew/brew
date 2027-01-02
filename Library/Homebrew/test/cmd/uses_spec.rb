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

  context "when selecting dependents", :no_api do
    sig { returns(Formula) }
    let(:foo) { formula_depending_on("foo") }

    sig { params(name: String, dependencies: T.any(String, T::Hash[String, Symbol])).returns(Formula) }
    def formula_depending_on(name, *dependencies)
      formula(name) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/#{name}-1.0"
        dependencies.each { |dependency| depends_on dependency }
      end
    end

    sig { params(token: String, formula_dependencies: String).returns(Cask::Cask) }
    def cask_depending_on(token, *formula_dependencies)
      Cask::Cask.new(token) do
        T.bind(self, Cask::DSL)
        version "1.0"
        depends_on formula: formula_dependencies
      end
    end

    sig { params(formula: Formula).void }
    def install_keg(formula)
      formula.prefix.mkpath
      tab = Tab.empty
      tab.tabfile = formula.prefix/AbstractTab::FILENAME
      tab.write
      formula.opt_prefix.dirname.mkpath
      ln_s formula.prefix, formula.opt_prefix
    end

    sig { params(args: String, used_formulae: T::Array[Formula]).returns(Homebrew::Cmd::Uses) }
    def uses_cmd(*args, used_formulae: [foo])
      cmd = described_class.new([*args, *used_formulae.map(&:name)])
      allow(cmd.args.named).to receive(:to_formulae).and_return(used_formulae)
      cmd
    end

    it "fails an incomplete formula scan but still lists known dependents", :aggregate_failures do
      write_test_file(CoreTap.instance.new_formula_path("bar"), <<~RUBY)
        class Bar < Formula
          url "https://example.org/bar-1.0.tar.gz"
          depends_on "foo"
        end
      RUBY
      write_test_file(CoreTap.instance.new_formula_path("demo"), <<~RUBY)
        class Demo < Formula
          url "https://example.org/demo-1.0.tar.gz"
          depends_on ENV.fetch("DEPENDENCY", "foo")
        end
      RUBY

      expect { uses_cmd("--formula").run }
        .to output("bar\n").to_stdout.and output(/Failed to import: demo/).to_stderr
      expect(Homebrew).to have_failed
    end

    it "fails an incomplete cask scan", :aggregate_failures do
      write_test_file(CoreCaskTap.instance.cask_dir/"d/demo.rb", <<~RUBY)
        cask "demo" do
          depends_on formula: ENV.fetch("DEPENDENCY", "foo")
        end
      RUBY

      expect { uses_cmd("--cask").run }.to output(/metadata/).to_stderr
      expect(Homebrew).to have_failed
    end

    it "ignores dependents on formulae from taps that are not tapped" do
      allow(Formula).to receive(:all).and_return([
        formula_depending_on("bar", "foo"),
        formula_depending_on("baz", "untapped/tap/other"),
      ])

      expect { uses_cmd("--formula").run }.to output("bar\n").to_stdout
    end

    it "lists indirect dependents with --recursive" do
      bar = formula_depending_on("bar", "foo")
      baz = formula_depending_on("baz", "bar")
      stub_formula_loader(foo, call_original: true)
      stub_formula_loader(bar)
      allow(Formula).to receive(:all).and_return([bar, baz, formula_depending_on("qux")])

      expect { uses_cmd("--formula", "--recursive").run }.to output("bar\nbaz\n").to_stdout
    end

    it "lists only dependents that are not installed with --missing" do
      installed_dependent = formula_depending_on("installed-dependent", "foo")
      missing_dependent = formula_depending_on("missing-dependent", "foo")
      stub_formula_loader(foo, call_original: true)
      [foo, installed_dependent].each { |formula| install_keg(formula) }
      allow(Formula).to receive(:all).and_return([installed_dependent, missing_dependent])

      expect { uses_cmd("--formula", "--missing").run }.to output("missing-dependent\n").to_stdout
    end

    it "lists installed build dependents with --installed --include-build" do
      allow(Formula).to receive(:installed).and_return([formula_depending_on("bar", { "foo" => :build })])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask_depending_on("dependent-cask", "foo")])

      expect { uses_cmd("--installed", "--include-build").run }.to output("bar\ndependent-cask\n").to_stdout
    end

    it "lists installed formulae and casks that depend on every given formula at runtime with --installed" do
      qux = formula_depending_on("qux")
      bar = formula_depending_on("bar", "foo", "qux")
      baz = formula_depending_on("baz", "foo")
      [bar, baz].each { |formula| install_keg(formula) }
      allow(foo).to receive(:runtime_installed_formula_dependents).and_return([bar, baz])
      allow(qux).to receive(:runtime_installed_formula_dependents).and_return([bar])
      allow(Cask::Caskroom).to receive(:casks)
        .and_return([cask_depending_on("foo-cask", "foo"), cask_depending_on("both-cask", "foo", "qux")])

      expect { uses_cmd("--installed", used_formulae: [foo, qux]).run }.to output("bar\nboth-cask\n").to_stdout
    end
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

    it "loads only the casks whose API data names the used formula or one of its old names" do
      cmd = described_class.new(["--cask", "foo"])
      allow(cmd.args.named).to receive(:to_formulae)
        .and_return([instance_double(Formula, name: "foo", full_name: "foo")])
      allow(CoreCaskTap.instance).to receive(:installed?).and_return(false)
      allow(Homebrew::API::Internal).to receive(:formula_renames).and_return({ "oldfoo" => "foo" })
      allow(Homebrew::API::Internal).to receive(:cask_tokens_including)
        .with(["\"foo\"", "/foo\"", "\"oldfoo\"", "/oldfoo\""])
        .and_return(["app"])

      expect(Cask::Cask).to receive(:all).with(core_tokens: ["app"]).and_return([])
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

      it "loads only packages that lead to every used formula", :aggregate_failures do
        cmd = described_class.new(["--recursive", "foo", "baz"])
        allow(cmd.args.named).to receive(:to_formulae).and_return([
          instance_double(Formula, name: "foo", full_name: "foo"),
          instance_double(Formula, name: "baz", full_name: "baz"),
        ])

        expect(Formula).to receive(:all).with(core_names: ["head"]).and_return([])
        expect(Cask::Cask).to receive(:all).with(core_tokens: ["app"]).and_return([])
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
