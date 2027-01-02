# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

module CopHelper
  sig { params(source: String, file: T.nilable(T.any(String, Pathname, File, Tempfile))).returns(String) }
  def autocorrect_source(source, file = nil); end

  sig { params(source: String, file: T.nilable(T.any(String, Pathname, File, Tempfile))).returns(T::Array[RuboCop::Cop::Offense]) }
  def inspect_source(source, file = nil); end
end

class RuboCop::CLI
  sig { params(args: T::Array[String]).returns(Integer) }
  def run(args = nil); end
end

class RuboCop::Config
  sig { params(_arg0: String, _arg1: T.anything, _arg2: T.nilable(Proc)).returns(Object) }
  def dig(*_arg0, **_arg1, &_arg2); end

  sig { params(cop: T.any(String, T.class_of(RuboCop::Cop::Base))).returns(T::Hash[String, Object]) }
  def for_cop(cop); end

  sig { params(cop: T.any(String, T.class_of(RuboCop::Cop::Base))).returns(T::Hash[String, Object]) }
  def for_enabled_cop(cop); end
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

  sig { params(processed_source: RuboCop::AST::ProcessedSource, offset: Integer, original: RuboCop::AST::ProcessedSource).void }
  def begin_investigation(processed_source, offset: nil, original: nil); end

  sig { returns(RuboCop::Config) }
  def config; end

  sig { returns(String) }
  def cop_name; end

  sig { params(source: String, path: T.nilable(String)).returns(RuboCop::AST::ProcessedSource) }
  def parse(source, path = nil); end

  sig { returns(RuboCop::AST::ProcessedSource) }
  def processed_source; end

  sig { returns(T.nilable(Rubydex::Graph)) }
  def project_index; end

  sig { void }
  def self.exclude_from_registry; end
end

module RuboCop::Cop::CommentsHelp
  sig { params(node: RuboCop::AST::Node).returns(T::Enumerable[::Parser::Source::Comment]) }
  def comments_in_range(node); end

  sig { params(node: RuboCop::AST::Node).returns(::Parser::Source::Range) }
  def source_range_with_comment(node); end
end

class RuboCop::Cop::Corrector < ::Parser::Source::TreeRewriter
  sig { override.params(node_or_range: T.any(::Parser::Source::Comment, ::Parser::Source::Range, RuboCop::AST::Node), content: String).returns(T.self_type) }
  def insert_after(node_or_range, content); end

  sig { override.params(node_or_range: T.any(::Parser::Source::Comment, ::Parser::Source::Range, RuboCop::AST::Node), content: String).returns(T.self_type) }
  def insert_before(node_or_range, content); end

  sig { override.params(node_or_range: T.any(::Parser::Source::Comment, ::Parser::Source::Range, RuboCop::AST::Node)).returns(T.self_type) }
  def remove(node_or_range); end

  sig { override.params(node_or_range: T.any(::Parser::Source::Comment, ::Parser::Source::Range, RuboCop::AST::Node), content: String).returns(T.self_type) }
  def replace(node_or_range, content); end
end

module RuboCop::Cop::IgnoredNode
  sig { params(node: RuboCop::AST::Node).void }
  def ignore_node(node); end

  sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
  def part_of_ignored_node?(node); end

  private

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def ignored_nodes; end
end

class RuboCop::Cop::Layout::ClassStructure < ::RuboCop::Cop::Base
  private

  sig { params(node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::Node]) }
  def movable_span(node); end

  sig { params(node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::Node]) }
  def moved_group(node); end
end

class RuboCop::Cop::Layout::EmptyLineBetweenDefs < ::RuboCop::Cop::Base
  private

  sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(T::Boolean)) }
  def candidate?(node); end
end

class RuboCop::Cop::Metrics::Utils::AbcSizeCalculator
  sig { params(node: RuboCop::AST::Node, discount_repeated_attributes: T::Boolean).returns([Float, String]) }
  def self.calculate(node, discount_repeated_attributes: nil); end
end

class RuboCop::Cop::Metrics::Utils::CodeLengthCalculator
  sig { returns(Integer) }
  def calculate; end
end

module RuboCop::Cop::Metrics::Utils::RepeatedCsendDiscount
  sig { void }
  def reset_repeated_csend; end
end

module RuboCop::Cop::ProjectIndexHelp
  private

  sig { params(const_node: RuboCop::AST::ConstNode).returns(T.nilable(Rubydex::Declaration)) }
  def resolve_constant_in_index(const_node); end

  sig { params(path: String, other: String).returns(T::Boolean) }
  def same_file?(path, other); end
end

module RuboCop::Cop::RangeHelp
  private

  sig { params(range1: ::Parser::Source::Range, range2: ::Parser::Source::Range).returns(::Parser::Source::Range) }
  def add_range(range1, range2); end

  sig { params(start_pos: Integer, end_pos: Integer).returns(::Parser::Source::Range) }
  def range_between(start_pos, end_pos); end

  sig {
    params(range: ::Parser::Source::Range, include_final_newline: T::Boolean,
           buffer: ::Parser::Source::Buffer).returns(::Parser::Source::Range)
  }
  def range_by_whole_lines(range, include_final_newline: nil, buffer: nil); end

  sig { params(range: ::Parser::Source::Range).returns(::Parser::Source::Range) }
  def range_for_statement_removal(range); end

  sig { params(node: RuboCop::AST::Node).returns(::Parser::Source::Range) }
  def range_with_comments(node); end

  sig { params(node: RuboCop::AST::Node).returns(::Parser::Source::Range) }
  def range_with_comments_and_lines(node); end

  sig { params(range: ::Parser::Source::Range, side: Symbol).returns(::Parser::Source::Range) }
  def range_with_surrounding_comma(range, side = nil); end

  sig {
    params(
      range_positional: ::Parser::Source::Range,
      range:            ::Parser::Source::Range,
      side:             Symbol,
      newlines:         T::Boolean,
      whitespace:       T::Boolean,
      continuations:    T::Boolean,
      buffer:           ::Parser::Source::Buffer,
    ).returns(::Parser::Source::Range)
  }
  def range_with_surrounding_space(range_positional = nil, range: nil, side: nil, newlines: nil, whitespace: nil,
                                   continuations: nil, buffer: nil)
  end

  sig {
    params(
      source_buffer: ::Parser::Source::Buffer,
      line_number:   Integer,
      column:        T.any(Integer, T::Range[Integer]),
      length:        Integer,
    ).returns(::Parser::Source::Range)
  }
  def source_range(source_buffer, line_number, column, length = 1); end
end

class RuboCop::Cop::Registry
  sig { returns(T::Array[Symbol]) }
  def departments; end

  sig { returns(RuboCop::Cop::Registry) }
  def self.global; end

  sig { returns(T::Array[String]) }
  def names; end

  sig {
    params(
      name:              String,
      path:              T.nilable(String),
      warn:              T::Boolean,
      correct_namespace: T::Boolean,
    ).returns(String)
  }
  def qualified_cop_name(name, path, warn: true, correct_namespace: true); end

  sig { params(department: Symbol).returns(RuboCop::Cop::Registry) }
  def without_department(department); end
end

class RuboCop::Cop::Style::BisectedAttrAccessor::Macro
  sig { returns(T::Boolean) }
  def all_bisected?; end
end

module RuboCop::Cop::Util
  private

  sig { params(range: ::Parser::Source::Range).returns(T::Boolean) }
  def begins_its_line?(range); end

  sig { params(line_source: String).returns(T::Boolean) }
  def comment_line?(line_source); end

  sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
  def parentheses?(node); end
end

class RuboCop::DirectiveComment
  sig { returns(T::Boolean) }
  def start_with_marker?; end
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

  sig { void }
  def expect_no_corrections; end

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
