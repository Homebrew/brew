# typed: true
# frozen_string_literal: true

require "dependency"

RSpec.describe Dependency do
  subject(:formula) { instance_double(Formula, deps: [foo, bar, baz, qux], name: "f") }

  let(:foo) { build_dep(:foo) }

  let(:bar) { build_dep(:bar) }

  let(:baz) { build_dep(:baz) }

  let(:qux) { build_dep(:qux) }

  def build_dep(name, tags = [], deps = [])
    dep = Dependency.new(name.to_s, tags)
    allow(dep).to receive(:to_formula).and_return \
      instance_double(Formula, deps:, name:, full_name: name)
    dep
  end

  describe "::expand" do
    it "yields dependent and dependency pairs" do
      remaining = formula.deps.dup
      described_class.expand(formula) do |dependent, dep|
        expect([dependent, dep]).to eq([formula, remaining.shift])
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

  context "with differing options" do
    let!(:deps) do
      foo2 = build_dep(:foo, ["option"])
      baz2 = build_dep(:baz, ["option"])
      formula.deps << foo2 << baz2
      [foo2, bar, baz2, qux]
    end

    it "merges repeated dependencies" do
      expanded = described_class.expand(formula)
      expect([expanded.map(&:tags), expanded]).to eq([deps.map(&:tags), deps])
    end
  end

  it "merges tags without duplicating them" do
    foo2 = build_dep(:foo, ["option"])
    foo3 = build_dep(:foo, ["option"])
    formula.deps << foo2 << foo3

    expect(described_class.expand(formula).fetch(0).tags).to eq(%w[option])
  end

  context "with SKIP" do
    let(:deps) do
      f = instance_double(
        Formula,
        name: "f",
        deps: [
          build_dep(:foo, [], [bar, baz]),
          build_dep(:foo, [], [baz]),
        ],
      )

      described_class.expand(f) { |_dependent, dep| next Dependable::SKIP if %w[foo qux].include? dep.name }
    end

    it "skips parent but yields children" do
      expect(deps).to eq([bar, baz])
    end
  end

  it "keeps dependency but prunes recursive dependencies with KEEP_BUT_PRUNE_RECURSIVE_DEPS" do
    foo = build_dep(:foo, [:test], bar)
    baz = build_dep(:baz, [:test])
    f = instance_double(Formula, name: "f", deps: [foo, baz])

    deps = described_class.expand(f) { |_dependent, dep| next Dependable::KEEP_BUT_PRUNE_RECURSIVE_DEPS if dep.test? }

    expect(deps).to eq([foo, baz])
  end

  def shared_formula
    instance_double(Formula, deps: [], name: "shared", full_name: "shared")
  end

  def expand_shared_dependencies(first, second, cache_key:)
    f = instance_double(Formula, name: "f", full_name: "f", deps: [
      build_dep(:foo, [], [first]), build_dep(:bar, [], [second])
    ])
    described_class.expand(f, cache_key:, formula_cache: {}).map(&:name)
  end

  context "with a shared formula cache" do
    subject(:shared_dep) { described_class.new("shared") }

    let(:repeated_shared_dep) { described_class.new("shared") }

    it "reuses formulae from the provided formula cache", :aggregate_failures do
      expect(shared_dep).to receive(:to_formula).once.and_return(shared_formula)
      expect(repeated_shared_dep).not_to receive(:to_formula)
      names = expand_shared_dependencies(shared_dep, repeated_shared_dep, cache_key: "formula-cache-spec")
      expect(names).to eq(%w[shared foo bar])
    end
  end

  context "with different macOS bounds" do
    subject(:first_dep) { UsesFromMacOSDependency.new("shared", [], bounds: { since: :ventura }) }

    let(:second_dep) { UsesFromMacOSDependency.new("shared", [], bounds: { since: :sonoma }) }

    it "does not reuse formulae for uses_from_macos dependencies with different bounds", :aggregate_failures do
      expect(first_dep).to receive(:to_formula).once.and_return(shared_formula)
      expect(second_dep).to receive(:to_formula).once.and_return(shared_formula)
      names = expand_shared_dependencies(first_dep, second_dep, cache_key: "uses-from-macos-formula-cache-spec")
      expect(names).to eq(%w[shared foo bar])
    end
  end

  context "with different root cache keys" do
    subject(:child_dep) { described_class.new("child") }

    let(:roots) do
      shared_dep = build_dep(:shared, [], [child_dep])
      %w[f g].map { |name| instance_double(Formula, deps: [shared_dep], name:, full_name: name) }
    end

    it "converts the shared child once" do
      expect(child_dep).to receive(:to_formula).once.and_return(instance_double(Formula, deps: [], name: "child",
                                                                                         full_name: "child"))
      roots.each do |root|
        described_class.expand(root, cache_key:      "root-cache-key-spec",
                                     root_cache_key: "root-cache-key-spec-#{root.name}")
      end
    end
  end

  it "returns only the dependencies given as a collection as second argument" do
    expect([formula.deps, described_class.expand(formula, [bar, baz])]).to eq([[foo, bar, baz, qux], [bar, baz]])
  end

  context "when a dependency is cyclic" do
    let(:test_foo) { build_dep(:foo) }

    it "doesn't raise an error" do
      bar = build_dep(:bar, [], [test_foo])
      allow(test_foo).to receive(:to_formula).and_return \
        instance_double(Formula, deps: [bar], name: test_foo.name, full_name: test_foo.name)
      f = instance_double(Formula, name: "f", full_name: "f", deps: [test_foo, bar])
      expect { described_class.expand(f) }.not_to raise_error
    end
  end

  context "when a skipped dependency is cyclic" do
    let(:test_foo) { build_dep(:foo) }

    it "doesn't raise an error" do
      baz = build_dep(:baz, [], [test_foo])
      allow(test_foo).to receive(:to_formula).and_return \
        instance_double(Formula, deps: [baz], name: test_foo.name, full_name: test_foo.name)
      f = instance_double(Formula, name: "f", deps: [test_foo])
      expect { described_class.expand(f) { next Dependable::SKIP } }.not_to raise_error
    end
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
