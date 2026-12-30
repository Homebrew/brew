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

  describe "#run" do
    it "lists a formula's dependencies in name order on one line with --for-each" do
      %w[alpha zeta].each { |name| stubbed_formula(name) }
      stubbed_formula("foo", "zeta", "alpha")

      expect { described_class.new(%w[--formula --for-each foo]).run }.to output("foo: alpha zeta\n").to_stdout
    end

    context "with nested dependencies" do
      before do
        stubbed_formula("foo")
        stubbed_formula("bar", "foo")
        stubbed_formula("baz", "bar")
      end

      it "graphs the dependencies of dependencies" do
        expect { described_class.new(%w[--formula --graph --dot baz]).run }.to output(<<~EOS).to_stdout
          digraph {
            "baz" -> "bar"
            "bar" -> "foo"
          }
        EOS
      end

      it "only graphs direct dependencies with --direct" do
        expect { described_class.new(%w[--formula --graph --dot --direct baz]).run }.to output(<<~EOS).to_stdout
          digraph {
            "baz" -> "bar"
          }
        EOS
      end

      it "only draws direct dependencies in a tree with --direct" do
        expect { described_class.new(%w[--formula --tree --direct baz]).run }.to output("baz\n└── bar\n\n").to_stdout
      end
    end

    it "graphs each formula of a dependency cycle once" do
      stubbed_formula("foo", "bar")
      stubbed_formula("bar", "foo")

      expect { described_class.new(%w[--formula --graph --dot foo]).run }.to output(<<~EOS).to_stdout
        digraph {
          "foo" -> "bar"
          "bar" -> "foo"
        }
      EOS
    end
  end
end
