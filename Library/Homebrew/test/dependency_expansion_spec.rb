# typed: true
# frozen_string_literal: true

require "dependency"

RSpec.describe Dependency do
  let(:foo) { build_dep(:foo) }
  let(:bar) { build_dep(:bar) }
  let(:baz) { build_dep(:baz) }
  let(:qux) { build_dep(:qux) }
  let(:formula) { instance_double(Formula, deps: [foo, bar, baz, qux], name: "f") }

  def build_dep(name, tags = [], deps = [])
    dep = Dependency.new(name.to_s, tags)
    allow(dep).to receive(:to_formula).and_return \
      instance_double(Formula, deps:, name:, full_name: name)
    dep
  end

  describe "::expand" do
    it "yields dependent and dependency pairs" do
      i = 0
      described_class.expand(formula) do |dependent, dep|
        expect([dependent, formula.deps[i]]).to eq([formula, dep])
        i += 1
        nil
      end
    end

    it "returns the dependencies" do
      expect(described_class.expand(formula)).to eq(formula.deps)
    end

    it "prunes all when given a block with PRUNE" do
      expect(described_class.expand(formula) { next Dependable::PRUNE }).to be_empty
    end

    it "can prune selectively" do
      deps = described_class.expand(formula) do |_, dep|
        next Dependable::PRUNE if dep.name == "foo"
      end

      expect(deps).to eq([bar, baz, qux])
    end

    it "preserves dependency order" do
      allow(foo).to receive(:to_formula).and_return \
        instance_double(Formula, name: "foo", full_name: "foo", deps: [qux, baz])
      expect(described_class.expand(formula)).to eq([qux, baz, foo, bar])
    end
  end

  it "skips optionals by default" do
    deps = [build_dep(:foo, [:optional]), bar, baz, qux]
    f = instance_double(Formula, deps:, build: instance_double(BuildOptions, with?: false), name: "f")
    expect(described_class.expand(f)).to eq([bar, baz, qux])
  end

  it "keeps recommended dependencies by default" do
    deps = [build_dep(:foo, [:recommended]), bar, baz, qux]
    f = instance_double(Formula, deps:, build: instance_double(BuildOptions, with?: true), name: "f")
    expect(described_class.expand(f)).to eq(deps)
  end

  it "merges repeated dependencies with differing options" do
    foo2 = build_dep(:foo, ["option"])
    baz2 = build_dep(:baz, ["option"])
    formula.deps << foo2 << baz2
    deps = [foo2, bar, baz2, qux]
    expanded = described_class.expand(formula)
    expect([expanded.map(&:tags), expanded]).to eq([deps.map(&:tags), deps])
  end

  it "merges tags without duplicating them" do
    foo2 = build_dep(:foo, ["option"])
    foo3 = build_dep(:foo, ["option"])
    formula.deps << foo2 << foo3

    expect(described_class.expand(formula).fetch(0).tags).to eq(%w[option])
  end

  it "skips parent but yields children with SKIP" do
    f = instance_double(
      Formula,
      name: "f",
      deps: [
        build_dep(:foo, [], [bar, baz]),
        build_dep(:foo, [], [baz]),
      ],
    )

    deps = described_class.expand(f) do |_dependent, dep|
      next Dependable::SKIP if %w[foo qux].include? dep.name
    end

    expect(deps).to eq([bar, baz])
  end

  it "keeps dependency but prunes recursive dependencies with KEEP_BUT_PRUNE_RECURSIVE_DEPS" do
    foo = build_dep(:foo, [:test], bar)
    baz = build_dep(:baz, [:test])
    f = instance_double(Formula, name: "f", deps: [foo, baz])

    deps = described_class.expand(f) do |_dependent, dep|
      next Dependable::KEEP_BUT_PRUNE_RECURSIVE_DEPS if dep.test?
    end

    expect(deps).to eq([foo, baz])
  end

  it "reuses formulae from the provided formula cache", :aggregate_failures do
    shared_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
    shared_dep = described_class.new("shared")
    repeated_shared_dep = described_class.new("shared")
    expect(shared_dep).to receive(:to_formula).once.and_return(shared_formula)
    expect(repeated_shared_dep).not_to receive(:to_formula)
    f = instance_double(
      Formula,
      name:      "f",
      full_name: "f",
      deps:      [
        build_dep(:foo, [], [shared_dep]),
        build_dep(:bar, [], [repeated_shared_dep]),
      ],
    )

    deps = described_class.expand(f, cache_key: "formula-cache-spec", formula_cache: {})

    expect(deps.map(&:name)).to eq(%w[shared foo bar])
  end

  it "does not reuse formulae for uses_from_macos dependencies with different bounds", :aggregate_failures do
    first_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
    second_formula = instance_double(Formula, deps: [], name: "shared", full_name: "shared")
    first_dep = UsesFromMacOSDependency.new("shared", [], bounds: { since: :ventura })
    second_dep = UsesFromMacOSDependency.new("shared", [], bounds: { since: :sonoma })
    expect(first_dep).to receive(:to_formula).once.and_return(first_formula)
    expect(second_dep).to receive(:to_formula).once.and_return(second_formula)
    f = instance_double(
      Formula,
      name:      "f",
      full_name: "f",
      deps:      [
        build_dep(:foo, [], [first_dep]),
        build_dep(:bar, [], [second_dep]),
      ],
    )

    deps = described_class.expand(f, cache_key: "uses-from-macos-formula-cache-spec", formula_cache: {})

    expect(deps.map(&:name)).to eq(%w[shared foo bar])
  end

  it "shares recursive expansions between roots with different root cache keys" do
    child_formula = instance_double(Formula, deps: [], name: "child", full_name: "child")
    child_dep = described_class.new("child")
    expect(child_dep).to receive(:to_formula).once.and_return(child_formula)
    shared_dep = build_dep(:shared, [], [child_dep])
    roots = %w[f g].map { |name| instance_double(Formula, deps: [shared_dep], name:, full_name: name) }

    roots.each do |root|
      described_class.expand(root, cache_key:      "root-cache-key-spec",
                                   root_cache_key: "root-cache-key-spec-#{root.name}")
    end
  end

  it "returns only the dependencies given as a collection as second argument" do
    expect([formula.deps, described_class.expand(formula, [bar, baz])]).to eq([[foo, bar, baz, qux], [bar, baz]])
  end

  it "doesn't raise an error when a dependency is cyclic" do
    foo = build_dep(:foo)
    bar = build_dep(:bar, [], [foo])
    allow(foo).to receive(:to_formula).and_return \
      instance_double(Formula, deps: [bar], name: foo.name, full_name: foo.name)
    f = instance_double(Formula, name: "f", full_name: "f", deps: [foo, bar])
    expect { described_class.expand(f) }.not_to raise_error
  end

  it "doesn't raise an error when a skipped dependency is cyclic" do
    foo = build_dep(:foo)
    baz = build_dep(:baz, [], [foo])
    allow(foo).to receive(:to_formula).and_return \
      instance_double(Formula, deps: [baz], name: foo.name, full_name: foo.name)
    f = instance_double(Formula, name: "f", deps: [foo])
    expect { described_class.expand(f) { next Dependable::SKIP } }.not_to raise_error
  end

  it "skips dependencies on the dependent itself" do
    f = instance_double(Formula, name: "f", deps: [build_dep(:f), bar])
    deps = described_class.expand(f) { next Dependable::KEEP_BUT_PRUNE_RECURSIVE_DEPS }
    expect(deps).to eq([bar])
  end

  it "cleans the expand stack", :aggregate_failures do
    foo = build_dep(:foo)
    allow(foo).to receive(:to_formula).and_raise(FormulaUnavailableError, foo.name)
    f = instance_double(Formula, name: "f", deps: [foo])
    expect { described_class.expand(f) }.to raise_error(FormulaUnavailableError)
    expect(described_class.expand_stack).to be_empty
  end
end
