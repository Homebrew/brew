# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

class RuboCop::AST::BlockNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(T.any(RuboCop::AST::SendNode, RuboCop::AST::SuperNode, RuboCop::AST::LambdaNode, RuboCop::AST::IndexNode)) }
  def send_node; end
end

class RuboCop::AST::ClassNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end
end

class RuboCop::AST::DefNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(Symbol) }
  def method_name; end
end

module RuboCop::AST::Descendence
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def child_nodes; end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def descendants; end

  sig { params(types: Symbol, block: T.proc.params(node: RuboCop::AST::Node).void).returns(T.self_type) }
  sig { params(types: Symbol).returns(T::Enumerator[RuboCop::AST::Node]) }
  def each_child_node(*types, &block); end

  sig { params(types: Symbol, block: T.proc.params(node: RuboCop::AST::Node).void).returns(T.self_type) }
  sig { params(types: Symbol).returns(T::Enumerator[RuboCop::AST::Node]) }
  def each_descendant(*types, &block); end

  sig { params(types: Symbol, block: T.proc.params(node: RuboCop::AST::Node).void).returns(T.self_type) }
  sig { params(types: Symbol).returns(T::Enumerator[RuboCop::AST::Node]) }
  def each_node(*types, &block); end
end

module RuboCop::AST::HashElementNode
  sig { returns(RuboCop::AST::Node) }
  def key; end

  sig { returns(RuboCop::AST::Node) }
  def value; end
end

class RuboCop::AST::HashNode < ::RuboCop::AST::Node
  sig { returns(T::Array[RuboCop::AST::PairNode]) }
  def pairs; end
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

class RuboCop::AST::Node
  sig { returns(T::Boolean) }
  def alias_type?; end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def ancestors; end

  sig { returns(T::Boolean) }
  def and_asgn_type?; end

  sig { returns(T::Boolean) }
  def and_type?; end

  sig { returns(T::Boolean) }
  def any_block_type?; end

  sig { returns(T::Boolean) }
  def any_def_type?; end

  sig { returns(T::Boolean) }
  def any_match_pattern_type?; end

  sig { returns(T::Boolean) }
  def any_str_type?; end

  sig { returns(T::Boolean) }
  def any_sym_type?; end

  sig { returns(T::Boolean) }
  def arg_expr_type?; end

  sig { returns(T::Boolean) }
  def arg_type?; end

  sig { returns(T::Boolean) }
  def args_type?; end

  sig { returns(T::Boolean) }
  def argument_type?; end

  sig { returns(T::Boolean) }
  def array_pattern_type?; end

  sig { returns(T::Boolean) }
  def array_pattern_with_tail_type?; end

  sig { returns(T::Boolean) }
  def array_type?; end

  sig { returns(T::Boolean) }
  def back_ref_type?; end

  sig { returns(T::Boolean) }
  def begin_type?; end

  sig { returns(T::Boolean) }
  def block_pass_type?; end

  sig { returns(T::Boolean) }
  def block_type?; end

  sig { returns(T::Boolean) }
  def blockarg_expr_type?; end

  sig { returns(T::Boolean) }
  def blockarg_type?; end

  sig { returns(T::Boolean) }
  def blocknilarg_type?; end

  sig { returns(T::Boolean) }
  def boolean_type?; end

  sig { returns(T::Boolean) }
  def break_type?; end

  sig { returns(T::Boolean) }
  def call_type?; end

  sig { returns(T::Boolean) }
  def case_match_type?; end

  sig { returns(T::Boolean) }
  def case_type?; end

  sig { returns(T::Boolean) }
  def casgn_type?; end

  sig { returns(T::Boolean) }
  def cbase_type?; end

  sig { returns(T::Array[T.untyped]) }
  def children; end

  sig { returns(T::Boolean) }
  def class_type?; end

  sig { returns(T::Boolean) }
  def complex_type?; end

  sig { returns(T.nilable(String)) }
  def const_name; end

  sig { returns(T::Boolean) }
  def const_pattern_type?; end

  sig { returns(T::Boolean) }
  def const_type?; end

  sig { returns(T::Boolean) }
  def csend_type?; end

  sig { returns(T::Boolean) }
  def cvar_type?; end

  sig { returns(T::Boolean) }
  def cvasgn_type?; end

  sig { returns(T::Boolean) }
  def def_type?; end

  sig { returns(T::Boolean) }
  def defined_type?; end

  sig { returns(T::Boolean) }
  def defs_type?; end

  sig { returns(T::Boolean) }
  def dstr_type?; end

  sig { returns(T::Boolean) }
  def dsym_type?; end

  sig { params(types: Symbol, block: T.proc.params(node: RuboCop::AST::Node).void).returns(T.self_type) }
  sig { params(types: Symbol).returns(T::Enumerator[RuboCop::AST::Node]) }
  def each_ancestor(*types, &block); end

  sig { returns(T::Boolean) }
  def eflipflop_type?; end

  sig { returns(T::Boolean) }
  def empty_else_type?; end

  sig { returns(T::Boolean) }
  def ensure_type?; end

  sig { returns(T::Boolean) }
  def erange_type?; end

  sig { returns(T::Boolean) }
  def false_type?; end

  sig { returns(T::Boolean) }
  def find_pattern_type?; end

  sig { returns(T::Boolean) }
  def float_type?; end

  sig { returns(T::Boolean) }
  def for_type?; end

  sig { returns(T::Boolean) }
  def forward_arg_type?; end

  sig { returns(T::Boolean) }
  def forward_args_type?; end

  sig { returns(T::Boolean) }
  def forwarded_args_type?; end

  sig { returns(T::Boolean) }
  def forwarded_kwrestarg_type?; end

  sig { returns(T::Boolean) }
  def forwarded_restarg_type?; end

  sig { returns(T::Boolean) }
  def gvar_type?; end

  sig { returns(T::Boolean) }
  def gvasgn_type?; end

  sig { returns(T::Boolean) }
  def hash_pattern_type?; end

  sig { returns(T::Boolean) }
  def hash_type?; end

  sig { returns(T::Boolean) }
  def ident_type?; end

  sig { returns(T::Boolean) }
  def if_guard_type?; end

  sig { returns(T::Boolean) }
  def if_type?; end

  sig { returns(T::Boolean) }
  def iflipflop_type?; end

  sig { returns(T::Boolean) }
  def in_match_type?; end

  sig { returns(T::Boolean) }
  def in_pattern_type?; end

  sig { returns(T::Boolean) }
  def index_type?; end

  sig { returns(T::Boolean) }
  def indexasgn_type?; end

  sig { returns(T::Boolean) }
  def int_type?; end

  sig { returns(T::Boolean) }
  def irange_type?; end

  sig { returns(T::Boolean) }
  def itarg_type?; end

  sig { returns(T::Boolean) }
  def itblock_type?; end

  sig { returns(T::Boolean) }
  def ivar_type?; end

  sig { returns(T::Boolean) }
  def ivasgn_type?; end

  sig { returns(T::Boolean) }
  def kwarg_type?; end

  sig { returns(T::Boolean) }
  def kwargs_type?; end

  sig { returns(T::Boolean) }
  def kwbegin_type?; end

  sig { returns(T::Boolean) }
  def kwnilarg_type?; end

  sig { returns(T::Boolean) }
  def kwoptarg_type?; end

  sig { returns(T::Boolean) }
  def kwrestarg_type?; end

  sig { returns(T::Boolean) }
  def kwsplat_type?; end

  sig { returns(T::Boolean) }
  def lambda_type?; end

  sig { returns(T::Boolean) }
  def lvar_type?; end

  sig { returns(T::Boolean) }
  def lvasgn_type?; end

  sig { returns(T::Boolean) }
  def masgn_type?; end

  sig { returns(T::Boolean) }
  def match_alt_type?; end

  sig { returns(T::Boolean) }
  def match_as_type?; end

  sig { returns(T::Boolean) }
  def match_current_line_type?; end

  sig { returns(T::Boolean) }
  def match_nil_pattern_type?; end

  sig { returns(T::Boolean) }
  def match_pattern_p_type?; end

  sig { returns(T::Boolean) }
  def match_pattern_type?; end

  sig { returns(T::Boolean) }
  def match_rest_type?; end

  sig { returns(T::Boolean) }
  def match_var_type?; end

  sig { returns(T::Boolean) }
  def match_with_lvasgn_type?; end

  sig { returns(T::Boolean) }
  def match_with_trailing_comma_type?; end

  sig { returns(T::Boolean) }
  def mlhs_type?; end

  sig { returns(T::Boolean) }
  def module_type?; end

  sig { returns(T::Boolean) }
  def multiline?; end

  sig { returns(T::Boolean) }
  def next_type?; end

  sig { returns(T::Boolean) }
  def nil_type?; end

  sig { returns(T::Boolean) }
  def not_type?; end

  sig { returns(T::Boolean) }
  def nth_ref_type?; end

  sig { returns(T::Boolean) }
  def numargs_type?; end

  sig { returns(T::Boolean) }
  def numblock_type?; end

  sig { returns(T::Boolean) }
  def numeric_type?; end

  sig { returns(T::Boolean) }
  def objc_kwarg_type?; end

  sig { returns(T::Boolean) }
  def objc_restarg_type?; end

  sig { returns(T::Boolean) }
  def objc_varargs_type?; end

  sig { returns(T::Boolean) }
  def op_asgn_type?; end

  sig { returns(T::Boolean) }
  def optarg_type?; end

  sig { returns(T::Boolean) }
  def or_asgn_type?; end

  sig { returns(T::Boolean) }
  def or_type?; end

  sig { returns(T::Boolean) }
  def pair_type?; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def parent; end

  sig { returns(T::Boolean) }
  def pin_type?; end

  sig { returns(T::Boolean) }
  def postexe_type?; end

  sig { returns(T::Boolean) }
  def preexe_type?; end

  sig { returns(T::Boolean) }
  def procarg0_type?; end

  sig { returns(T::Boolean) }
  def range_type?; end

  sig { returns(T::Boolean) }
  def rational_type?; end

  sig { returns(T::Boolean) }
  def redo_type?; end

  sig { returns(T::Boolean) }
  def regexp_type?; end

  sig { returns(T::Boolean) }
  def regopt_type?; end

  sig { returns(T::Boolean) }
  def resbody_type?; end

  sig { returns(T::Boolean) }
  def rescue_type?; end

  sig { returns(T::Boolean) }
  def restarg_expr_type?; end

  sig { returns(T::Boolean) }
  def restarg_type?; end

  sig { returns(T::Boolean) }
  def retry_type?; end

  sig { returns(T::Boolean) }
  def return_type?; end

  sig { returns(T::Boolean) }
  def sclass_type?; end

  sig { returns(T::Boolean) }
  def self_type?; end

  sig { returns(T::Boolean) }
  def send_type?; end

  sig { returns(T::Boolean) }
  def shadowarg_type?; end

  sig { returns(T::Boolean) }
  def single_line?; end

  sig { returns(T.nilable(String)) }
  def source; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def source_range; end

  sig { returns(T::Boolean) }
  def splat_type?; end

  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(String)) }
  def str_content(param0 = nil); end

  sig { returns(T::Boolean) }
  def str_type?; end

  sig { returns(T::Boolean) }
  def super_type?; end

  sig { returns(T::Boolean) }
  def sym_type?; end

  sig { returns(T::Boolean) }
  def true_type?; end

  sig { params(types: Symbol).returns(T::Boolean) }
  def type?(*types); end

  sig { returns(T::Boolean) }
  def undef_type?; end

  sig { returns(T::Boolean) }
  def unless_guard_type?; end

  sig { returns(T::Boolean) }
  def until_post_type?; end

  sig { returns(T::Boolean) }
  def until_type?; end

  sig { returns(T::Boolean) }
  def when_type?; end

  sig { returns(T::Boolean) }
  def while_post_type?; end

  sig { returns(T::Boolean) }
  def while_type?; end

  sig { returns(T::Boolean) }
  def xstr_type?; end

  sig { returns(T::Boolean) }
  def yield_type?; end

  sig { returns(T::Boolean) }
  def zsuper_type?; end
end

module RuboCop::AST::ParameterizedNode
  sig { returns(T::Boolean) }
  def arguments?; end
end

module RuboCop::AST::ParameterizedNode::RestArguments
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def arguments; end

  sig { returns(T::Boolean) }
  def arguments?; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def first_argument; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def last_argument; end
end

class RuboCop::AST::ProcessedSource
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def ast; end

  sig { returns(::Parser::Source::Buffer) }
  def buffer; end

  sig { returns(T::Array[::Parser::Source::Comment]) }
  def comments; end

  sig { returns(T::Array[String]) }
  def lines; end
end

class RuboCop::AST::SymbolNode < ::RuboCop::AST::Node
  sig { returns(Symbol) }
  def value; end
end
