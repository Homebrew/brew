# typed: strict
# frozen_string_literal: true

require "cmd/deps"

RSpec.describe Homebrew::Cmd::Deps do
  sig {
    params(name: String, dependencies: T.any(String, T::Hash[String, Symbol], T::Hash[Symbol, Symbol]))
      .returns(Formula)
  }
  def stubbed_formula(name, *dependencies)
    stubbed = formula(name) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0"
      dependencies.each { |dependency| depends_on dependency }
    end
    stub_formula_loader(stubbed)
    stubbed
  end

  describe "#run" do
    it "reads casks as well as formulae from a Brewfile", :cask do
      stubbed_formula("foo")
      brewfile = mktmpdir/"Brewfile"
      brewfile.write "brew \"foo\"\ncask \"local-caffeine\"\n"

      expect { described_class.new(["--for-each", "--brewfile=#{brewfile}"]).run }
        .to output("foo: \nlocal-caffeine: \n").to_stdout
    end

    context "with --installed and no named arguments", :cask do
      before do
        allow(Formula).to receive(:installed).and_return([stubbed_formula("foo")])
        allow(Cask::Caskroom).to receive(:casks).and_return([Cask::CaskLoader.load("local-caffeine")])
      end

      it "lists installed formulae and casks" do
        expect { described_class.new(["--installed"]).run }.to output("foo: \nlocal-caffeine: \n").to_stdout
      end

      it "only lists installed formulae with --formula" do
        expect { described_class.new(%w[--installed --formula]).run }.to output("foo: \n").to_stdout
      end

      it "only lists installed casks with --cask" do
        expect { described_class.new(%w[--installed --cask]).run }.to output("local-caffeine: \n").to_stdout
      end
    end

    it "lists the requirements of dependencies with --include-requirements" do
      stubbed_formula("foo", { arch: :x86_64 })
      stubbed_formula("bar", "foo")

      expect { described_class.new(%w[--formula --include-requirements bar]).run }
        .to output(":x86_64 architecture\nfoo\n").to_stdout
    end

    it "prints the full names of dependencies with --full-name" do
      tapped = formula("tapped", tap: Tap.fetch("user/repo"), url: "https://brew.sh/tapped-1.0")
      stub_formula_loader(tapped, "tapped")
      stubbed_formula("bar", "tapped")

      expect { described_class.new(%w[--formula --direct --full-name bar]).run }
        .to output("user/repo/tapped\n").to_stdout
    end

    it "marks the type of each dependency with --annotate" do
      stubbed_formula("baz", "bar", { "build" => :build }, { "test" => :test }, { "optional" => :optional },
                      { "recommended" => :recommended })
      args = %w[--formula --annotate --direct --include-build --include-test --include-optional baz]

      expect { described_class.new(args).run }.to output(<<~EOS).to_stdout
        bar
        build [build]
        optional [optional]
        recommended [recommended]
        test [test]
      EOS
    end

    it "warns about formulae without a head spec with --HEAD" do
      with_head = formula("with-head", spec: :head) do
        T.bind(self, T.class_of(Formula))
        head "https://github.com/Homebrew/brew.git"
      end
      stub_formula_loader(with_head)
      stubbed_formula("foo")

      expect { described_class.new(%w[--formula --HEAD with-head foo]).run }
        .to output(/No head spec for foo, using stable spec instead/).to_stderr
    end
  end
end
