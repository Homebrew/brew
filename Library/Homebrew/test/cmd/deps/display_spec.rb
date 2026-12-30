# typed: strict
# frozen_string_literal: true

require "cmd/deps"

RSpec.describe Homebrew::Cmd::Deps do
  sig { params(name: String, dependencies: T.any(String, T::Hash[String, Symbol])).returns(Formula) }
  def stubbed_formula(name, *dependencies)
    stubbed = formula(name) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0"
      dependencies.each { |dependency| depends_on dependency }
    end
    stub_formula_loader(stubbed)
    stubbed
  end

  sig { params(formula: Formula).void }
  def install(formula)
    formula.prefix.mkpath
    FileUtils.touch formula.prefix/AbstractTab::FILENAME
    formula.opt_prefix.dirname.mkpath
    FileUtils.ln_s formula.prefix, formula.opt_prefix
  end

  describe "#run" do
    test_each_hash({ "os" => "linux", "arch" => "arm" }) do |flag, value|
      it "explains that --#{flag} stops it using runtime dependencies" do
        ENV.delete("HOMEBREW_NO_ENV_HINTS")
        stubbed_formula("foo")

        expect { described_class.new(["--formula", "--#{flag}=#{value}", "foo"]).run }
          .to output(/not the actual runtime dependencies because --#{flag} was passed\./).to_stderr
      end
    end

    it "prints a DOT graph that styles each type of dependency" do
      %w[bar build test optional recommended].each { |name| stubbed_formula(name) }
      stubbed_formula("baz", "bar", { "build" => :build }, { "test" => :test }, { "optional" => :optional },
                      { "recommended" => :recommended })
      args = %w[--formula --graph --dot --include-build --include-test --include-optional baz]

      expect { described_class.new(args).run }.to output(<<~EOS).to_stdout
        digraph {
          "baz" -> "bar"
          "baz" -> "build" [style = dotted] # :build
          "baz" -> "test" [arrowhead = empty] # :test
          "baz" -> "optional" [color = red] # :optional
          "baz" -> "recommended" [color = green] # :recommended
        }
      EOS
    end

    it "opens the graph in a browser without --dot" do
      stubbed_formula("foo")
      stubbed_formula("bar", "foo")
      dot_code = "digraph {\n  \"bar\" -> \"foo\"\n}"

      expect(Utils::Browser).to receive(:open)
        .with("https://dreampuf.github.io/GraphvizOnline/##{ERB::Util.url_encode(dot_code)}")

      described_class.new(%w[--formula --graph bar]).run
    end

    it "prints a tree for each installed formula with --tree --installed" do
      allow(Formula).to receive(:installed).and_return([stubbed_formula("foo"), stubbed_formula("bar", "foo")])

      expect { described_class.new(%w[--formula --tree --installed]).run }
        .to output("bar\n└── foo\n\nfoo\n\n").to_stdout
    end

    it "lists the installed dependencies of each installed formula with --installed" do
      install stubbed_formula("foo")
      stubbed_formula("missing")
      allow(Formula).to receive(:installed).and_return([stubbed_formula("bar", "foo", "missing")])

      expect { described_class.new(%w[--formula --installed]).run }.to output("bar: foo\n").to_stdout
    end

    it "lists the dependencies of every available formula and cask without arguments", :cask do
      stubbed_formula("unar")
      allow(Formula).to receive(:all).and_return([stubbed_formula("foo"), stubbed_formula("bar", "foo")])
      allow(Cask::Cask).to receive(:all).and_return([Cask::CaskLoader.load("with-depends-on-formula")])

      expect { described_class.new([]).run }
        .to output("bar: foo\nfoo: \nwith-depends-on-formula: unar\n").to_stdout
    end

    it "lists the dependencies of each given formula on its own line with --for-each" do
      stubbed_formula("foo")
      stubbed_formula("bar", "foo")

      expect { described_class.new(%w[--formula --for-each foo bar]).run }.to output("bar: foo\nfoo: \n").to_stdout
    end

    it "requires a formula when a Brewfile provides none" do
      brewfile = mktmpdir/"Brewfile"
      brewfile.write "tap \"user/repo\"\n"

      expect { described_class.new(["--brewfile=#{brewfile}"]).run }.to raise_error(FormulaUnspecifiedError)
    end
  end
end
