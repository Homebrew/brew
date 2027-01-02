# typed: strict
# frozen_string_literal: true

require "rubocops/caveats"
require "rubocops/shared/helper_functions"

RSpec.describe RuboCop::Cop::HelperFunctions do
  # The helpers are instance methods of the cops that include the module.
  sig { returns(RuboCop::Cop::HelperFunctions) }
  def cop = RuboCop::Cop::FormulaAudit::Caveats.new

  sig { params(source: String).returns(RuboCop::AST::Node) }
  def parse(source)
    RuboCop::ProcessedSource.new(source, RuboCop::TargetRuby::DEFAULT_VERSION).ast || raise("Failed to parse source")
  end

  it "caches descendant send nodes for the current source" do
    processed_source = RuboCop::ProcessedSource.new("class Foo; bar; end", RuboCop::TargetRuby::DEFAULT_VERSION)
    node = processed_source.ast
    raise "Failed to parse source" unless node

    first = described_class.descendant_send_nodes(processed_source, node)
    again = described_class.descendant_send_nodes(processed_source, node)

    other_source = RuboCop::ProcessedSource.new("class Foo; baz; end", RuboCop::TargetRuby::DEFAULT_VERSION)
    other_node = other_source.ast
    raise "Failed to parse source" unless other_node

    expect([first.equal?(again), first.equal?(described_class.descendant_send_nodes(other_source, other_node))])
      .to eq([true, false])
  end

  describe "#node_equals?" do
    it "compares `true`, `false` and `nil` literals with their values", :aggregate_failures do
      expect(cop.node_equals?(parse("true"), true)).to be true
      expect(cop.node_equals?(parse("false"), false)).to be true
      expect(cop.node_equals?(parse("nil"), nil)).to be true
      expect(cop.node_equals?(parse("nil"), false)).to be false
    end
  end

  describe "#parameters" do
    it "returns no parameters for a node that is not a method call" do
      expect(cop.parameters(parse('"foo"'))).to eq([])
    end
  end

  describe "#method_called?" do
    it "matches when the node itself is the method call" do
      expect(cop.method_called?(parse('head "https://brew.sh/foo.git"'), :head)).to be true
    end
  end

  describe "#block_method_called_in_block?" do
    it "finds the methods and blocks called in a block with several statements", :aggregate_failures do
      block = parse(<<~RUBY)
        resource "foo" do
          url "https://brew.sh/foo-1.0.tgz"
          patch do
          end
          VERSION = "1.0"
        end
      RUBY
      raise "Failed to parse a block" unless block.is_a?(RuboCop::AST::BlockNode)

      expect(cop.block_method_called_in_block?(block, :url)).to be true
      expect(cop.block_method_called_in_block?(block, :patch)).to be true
      expect(cop.block_method_called_in_block?(block, :sha256)).to be false
    end
  end

  describe "#find_every_func_call_by_name" do
    it "returns every call without a receiver when no name is given" do
      processed_source = RuboCop::ProcessedSource.new("foo\nbar.baz\nqux 1\n", RuboCop::TargetRuby::DEFAULT_VERSION)
      investigating_cop = RuboCop::Cop::FormulaAudit::Caveats.new
      investigating_cop.begin_investigation(processed_source)

      expect(investigating_cop.find_every_func_call_by_name(processed_source.ast).map(&:method_name))
        .to eq([:foo, :bar, :qux])
    end
  end
end
