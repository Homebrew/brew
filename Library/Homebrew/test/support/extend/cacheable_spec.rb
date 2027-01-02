# typed: strict
# frozen_string_literal: true

RSpec.describe Cacheable::Registry do
  it "clears cached dependency expansions between examples" do
    dependent = formula(url: "foo-1.0")
    stub_formula_loader formula("bar", url: "bar-1.0")
    Dependency.expand(dependent, [Dependency.new("bar")], cache_key: "test")

    described_class.clear_all_caches

    expect(Dependency.expand(dependent, [], cache_key: "test")).to be_empty
  end
end
