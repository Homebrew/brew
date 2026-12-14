# typed: true
# frozen_string_literal: true

require "dependable"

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
end
