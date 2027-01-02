# typed: true
# frozen_string_literal: true

require "dependable"
require "formula"

RSpec.describe Dependable do
  alias_matcher :be_a_build_dependency, :be_build

  subject(:dependable) do
    Class.new do
      include Dependable

      def initialize
        @tags = ["foo", "bar", :build]
      end
    end.new
  end

  it "treats the strings as options and the build tag as a build dependency" do
    expect(dependable).to be_a_build_dependency.and have_attributes(
      options:      have_attributes(as_flags: contain_exactly("--foo", "--bar")),
      optional?:    be_falsey,
      recommended?: be_falsey,
      no_linkage?:  be_falsey,
    )
  end

  describe "with no_linkage tag" do
    subject(:dependable_no_linkage) do
      Class.new do
        include Dependable

        def initialize
          @tags = [:no_linkage]
        end
      end.new
    end

    specify do
      expect(dependable_no_linkage).to be_no_linkage.and be_required
    end
  end

  describe "#prune_if_build_and_not_dependent?" do
    let(:f) { formula("foo", url: "foo-1.0") }

    it "only prunes a build dependency of a formula other than the one given", :aggregate_failures do
      expect(dependable.prune_if_build_and_not_dependent?(f, f)).to be false
      expect(dependable.prune_if_build_and_not_dependent?(formula("bar", url: "bar-1.0"), f)).to be true
    end

    it "only prunes a build dependency of an installed dependency when no formula is given", :aggregate_failures do
      dependency = Dependency.new("foo")
      allow(dependency).to receive(:installed?).and_return(true, false)

      expect(dependable.prune_if_build_and_not_dependent?(dependency)).to be true
      expect(dependable.prune_if_build_and_not_dependent?(dependency)).to be false
    end
  end
end
