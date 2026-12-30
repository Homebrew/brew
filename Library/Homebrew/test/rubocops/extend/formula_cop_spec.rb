# typed: strict
# frozen_string_literal: true

require "rubocops/caveats"

RSpec.describe RuboCop::Cop::FormulaCop do
  # `FormulaCop` is abstract, so its helpers are called on a concrete formula cop.
  sig { returns(RuboCop::Cop::FormulaCop) }
  def cop = RuboCop::Cop::FormulaAudit::Caveats.new

  sig { params(source: String).returns(RuboCop::AST::Node) }
  def parse(source)
    RuboCop::ProcessedSource.new(source, RuboCop::TargetRuby::DEFAULT_VERSION).ast || raise("Failed to parse source")
  end

  describe "#depends_on_name_type?" do
    it "matches a required dependency by name" do
      expect(cop.depends_on_name_type?(parse('depends_on "foo"'), "foo", :required)).to be true
    end

    it "does not match a required dependency with another name" do
      expect(cop.depends_on_name_type?(parse('depends_on "foo"'), "bar", :required)).to be false
    end

    it "does not match a build dependency as a required dependency" do
      expect(cop.depends_on_name_type?(parse('depends_on "foo" => :build'), "foo", :required)).to be false
    end

    it "does not match a dependency tagged with another type" do
      expect(cop.depends_on_name_type?(parse('depends_on "foo" => :test'), "foo", :build)).to be false
    end

    it "does not match an unknown dependency type" do
      expect(cop.depends_on_name_type?(parse('depends_on "foo"'), "foo", :runtime)).to be false
    end
  end
end
