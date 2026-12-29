# typed: strict
# frozen_string_literal: true

require "formula"

RSpec.describe DeprecateDisable::DSL do
  it "rejects more than one replacement" do
    expect do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        deprecate! date: "2020-01-01", because: :unmaintained, replacement_formula: "bar", replacement_cask: "baz"
      end
    end.to raise_error(ArgumentError,
                       "more than one of replacement, replacement_formula and/or replacement_cask specified!")
  end

  it "deprecates a replacement that does not say whether it is a formula or a cask" do
    expect do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        disable! date: "2020-01-01", because: :unmaintained, replacement: "bar"
      end
    end.to raise_error(MethodDeprecatedError, /disable!\(:replacement\).*disable!\(:replacement_formula\)/)
  end
end
