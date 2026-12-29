# typed: strict
# frozen_string_literal: true

require "cmd/deps"

RSpec.describe Homebrew::Cmd::Deps do
  sig { params(name: String, dependencies: T.any(String, T::Hash[T.any(String, Symbol), Symbol])).returns(Formula) }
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
    it "lists the requirements of dependencies with --include-requirements" do
      stubbed_formula("foo", { arch: :x86_64 })
      stubbed_formula("bar", "foo")

      expect { described_class.new(%w[--formula --include-requirements bar]).run }
        .to output(":x86_64 architecture\nfoo\n").to_stdout
    end
  end
end
