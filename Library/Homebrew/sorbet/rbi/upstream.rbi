# typed: strict

# This file contains temporary definitions for fixes that have
# been submitted upstream to https://github.com/sorbet/sorbet
# or https://github.com/Shopify/rbi-central.

# https://github.com/sorbet/sorbet/pull/11108
class CSV
  sig { params(path: String).returns(T::Array[T::Array[T.nilable(String)]]) }
  sig {
    params(
      path:    String,
      options: T::Hash[Symbol, T.untyped],
    ).returns(T.any(CSV::Table, T::Array[T::Array[T.untyped]]))
  }
  def self.read(path, options = {}); end
end

# https://github.com/Shopify/rbi-central/pull/458
class RuboCop::AST::Node
  sig { returns(T.nilable(String)) }
  def const_name; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def parent; end

  sig { returns(T.nilable(String)) }
  def source; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def source_range; end

  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(String)) }
  def str_content(param0 = nil); end
end

class RuboCop::AST::BlockNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(T.any(RuboCop::AST::SendNode, RuboCop::AST::SuperNode, RuboCop::AST::LambdaNode, RuboCop::AST::IndexNode)) }
  def send_node; end
end

class RuboCop::AST::HashNode < ::RuboCop::AST::Node
  sig { returns(T::Array[RuboCop::AST::PairNode]) }
  def pairs; end
end

class RuboCop::AST::ProcessedSource
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def ast; end

  sig { returns(T::Array[::Parser::Source::Comment]) }
  def comments; end
end

module RuboCop::AST::Descendence
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def child_nodes; end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def descendants; end
end

module RuboCop::AST::HashElementNode
  sig { returns(RuboCop::AST::Node) }
  def key; end

  sig { returns(RuboCop::AST::Node) }
  def value; end
end

module RuboCop::AST::MethodDispatchNode
  sig { returns(Symbol) }
  def method_name; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def receiver; end
end

module RuboCop::AST::MethodIdentifierPredicates
  sig { params(name: T.any(String, Symbol)).returns(T::Boolean) }
  def method?(name); end
end

module RuboCop::AST::ParameterizedNode::RestArguments
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def arguments; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def first_argument; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def last_argument; end
end

class RuboCop::Cop::Base
  sig {
    params(
      node_or_range: T.any(::Parser::Source::Comment, ::Parser::Source::Range, RuboCop::AST::Node),
      message:       T.nilable(String),
      severity:      T.nilable(T.any(String, Symbol)),
      block:         T.nilable(T.proc.params(corrector: RuboCop::Cop::Corrector).void),
    ).void
  }
  def add_offense(node_or_range, message: nil, severity: nil, &block); end

  sig { returns(RuboCop::AST::ProcessedSource) }
  def processed_source; end
end
