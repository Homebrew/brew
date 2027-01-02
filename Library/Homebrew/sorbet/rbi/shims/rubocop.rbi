# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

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

# `brew typecheck --update` trims `VariableForce` from the generated RBI.
class RuboCop::Cop::VariableForce::Variable
  sig { returns(RuboCop::AST::Node) }
  def declaration_node; end
end

class RuboCop::Cop::VariableForce::VariableTable < Object; end

module RuboCop::Ext::Comment
  sig { returns(::Parser::Source::Range) }
  def source_range; end
end

module RuboCop::RSpec::ExpectOffense
  sig { params(correction: String, loop: T::Boolean, source: T.nilable(String)).void }
  def expect_correction(correction, loop: true, source: nil); end

  sig { params(source: String, file: T.nilable(T.any(String, Pathname, File))).void }
  def expect_no_offenses(source, file = nil); end

  sig {
    params(
      source:       String,
      file:         T.nilable(T.any(String, Pathname, File)),
      severity:     T.nilable(Symbol),
      chomp:        T::Boolean,
      replacements: T.anything,
    ).void
  }
  def expect_offense(source, file = nil, severity: nil, chomp: false, **replacements); end
end
