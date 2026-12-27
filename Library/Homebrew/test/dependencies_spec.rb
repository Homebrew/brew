# typed: true
# frozen_string_literal: true

require "dependencies"
require "dependency"

RSpec.describe Dependencies do
  subject(:dependencies) { described_class.new }

  describe "#<<" do
    it "returns itself" do
      expect(dependencies << Dependency.new("foo")).to eq(dependencies)
    end

    it "preserves order" do
      hash = { 0 => "foo", 1 => "bar", 2 => "baz" }

      dependencies << Dependency.new(hash[0])
      dependencies << Dependency.new(hash[1])
      dependencies << Dependency.new(hash[2])

      dependencies.each_with_index do |dep, i|
        expect(dep.name).to eq(hash[i])
      end
    end
  end

  specify "#*" do
    dependencies << Dependency.new("foo")
    dependencies << Dependency.new("bar")
    expect(dependencies * ", ").to eq("foo, bar")
  end

  specify "#to_a" do
    dep = Dependency.new("foo")
    dependencies << dep
    expect(dependencies.to_a).to eq([dep])
  end

  specify "#to_ary" do
    dep = Dependency.new("foo")
    dependencies << dep
    expect(dependencies.to_ary).to eq([dep])
  end

  context "with dependencies of each type" do
    let(:foo) { Dependency.new("foo") }

    let(:bar) { Dependency.new("bar", [:optional]) }

    let(:baz) { Dependency.new("baz", [:build]) }

    let(:qux) { Dependency.new("qux", [:recommended]) }

    let(:quux) { Dependency.new("quux") }

    before { dependencies << foo << bar << baz << qux << quux }

    specify "groups dependencies by type", :aggregate_failures do
      expect(dependencies.required).to eq([foo, quux])
      expect(dependencies.optional).to eq([bar])
      expect(dependencies.build).to eq([baz])
      expect(dependencies.recommended).to eq([qux])
      expect(dependencies.default.sort_by(&:name)).to eq([foo, baz, quux, qux].sort_by(&:name))
    end
  end

  describe "comparison" do
    let!(:a) { described_class.new }

    let!(:b) { described_class.new }

    before do
      dep = Dependency.new("foo")

      a << dep
      b << dep
    end

    specify "equality", :aggregate_failures do
      expect(a).to eq(b)
      expect(a).to eql(b)

      b << Dependency.new("bar", [:optional])

      expect(a).not_to eq(b)
      expect(a).not_to eql(b)
    end
  end

  specify "#empty?", :aggregate_failures do
    expect(dependencies).to be_empty

    dependencies << Dependency.new("foo")
    expect(dependencies).not_to be_empty
  end

  specify "#inspect", :aggregate_failures do
    expect(dependencies.inspect).to eq("#<Dependencies: []>")

    dependencies << Dependency.new("foo")
    expect(dependencies.inspect).to eq("#<Dependencies: [#<Dependency: \"foo\" []>]>")
  end
end
