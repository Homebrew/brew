# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

RSpec.describe RuboCop::Cop::HelperFunctions do
  sig { returns(RuboCop::ProcessedSource) }
  subject(:processed_source) do
    RuboCop::ProcessedSource.new("class Foo; bar; end", RuboCop::TargetRuby::DEFAULT_VERSION)
  end

  sig { returns(RuboCop::AST::Node) }
  def node = processed_source.ast || raise("Failed to parse source")

  sig { returns(RuboCop::ProcessedSource) }
  let(:other_source) { RuboCop::ProcessedSource.new("class Foo; baz; end", RuboCop::TargetRuby::DEFAULT_VERSION) }

  it "caches descendant send nodes for the current source" do
    other_node = other_source.ast || raise("Failed to parse source")
    first = described_class.descendant_send_nodes(processed_source, node)
    again = described_class.descendant_send_nodes(processed_source, node)
    expect([first.equal?(again), first.equal?(described_class.descendant_send_nodes(other_source, other_node))])
      .to eq([true, false])
  end
end
