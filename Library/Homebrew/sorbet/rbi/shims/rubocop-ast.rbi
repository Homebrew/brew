# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

class RuboCop::AST::ArgNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(Symbol)) }
  def name; end
end

class RuboCop::AST::ArgsNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end
end

class RuboCop::AST::ArrayNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end

  sig { params(type: Symbol).returns(T.nilable(T::Boolean)) }
  def percent_literal?(type = nil); end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def values; end
end

class RuboCop::AST::AsgnNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def expression; end

  sig { override.returns(::Parser::Source::Map::Variable) }
  def loc; end

  sig { returns(Symbol) }
  def name; end
end

module RuboCop::AST::BasicLiteralNode
  sig { returns(T.nilable(T.any(Complex, Float, Integer, Rational, RuboCop::AST::Node, String, Symbol))) }
  def value; end
end

module RuboCop::AST::BinaryOperatorNode
  sig { returns(RuboCop::AST::Node) }
  def lhs; end
end

class RuboCop::AST::BlockNode < ::RuboCop::AST::Node
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def argument_list; end

  sig { returns(T.any(RuboCop::AST::ArgsNode, T::Array[RuboCop::AST::Node])) }
  def arguments; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def first_argument; end

  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end

  sig { returns(Symbol) }
  def method_name; end

  sig { returns(T.any(RuboCop::AST::SendNode, RuboCop::AST::SuperNode, RuboCop::AST::LambdaNode, RuboCop::AST::IndexNode)) }
  def send_node; end

  sig { override.returns(T::Boolean) }
  def single_line?; end
end

class RuboCop::AST::CasgnNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Constant) }
  def loc; end
end

class RuboCop::AST::ClassNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(RuboCop::AST::ConstNode) }
  def identifier; end

  sig { override.returns(::Parser::Source::Map::Definition) }
  def loc; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def parent_class; end
end

module RuboCop::AST::CollectionNode
  sig { params(_arg0: T.anything, _arg1: T.anything, _arg2: T.nilable(Proc)).returns(T::Boolean) }
  def any?(*_arg0, **_arg1, &_arg2); end

  sig { params(_arg0: T.anything, _arg1: T.anything, _arg2: T.nilable(Proc)).returns(T::Boolean) }
  def empty?(*_arg0, **_arg1, &_arg2); end

  sig { params(_arg0: Integer).returns(RuboCop::AST::Node) }
  sig {
    type_parameters(:U).params(
      _arg0: T.any(Integer, T.type_parameter(:U)),
    ).returns(T.any(RuboCop::AST::Node, T.type_parameter(:U)))
  }
  sig {
    type_parameters(:U).params(
      _arg0: Integer,
      _arg2: T.proc.params(index: Integer).returns(T.type_parameter(:U)),
    ).returns(T.any(RuboCop::AST::Node, T.type_parameter(:U)))
  }
  def fetch(*_arg0, **_arg1, &_arg2); end

  sig { returns(T::Enumerator[RuboCop::AST::Node]) }
  sig { params(_arg2: T.proc.params(node: RuboCop::AST::Node).returns(T.anything)).returns(T.nilable(RuboCop::AST::Node)) }
  sig {
    type_parameters(:U).params(
      _arg0: T.proc.returns(T.type_parameter(:U)),
      _arg2: T.proc.params(node: RuboCop::AST::Node).returns(T.anything),
    ).returns(T.any(RuboCop::AST::Node, T.type_parameter(:U)))
  }
  def find(*_arg0, **_arg1, &_arg2); end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  sig { params(_arg0: Integer).returns(T::Array[RuboCop::AST::Node]) }
  def first(*_arg0, **_arg1, &_arg2); end

  sig { type_parameters(:U).params(_arg0: T::Module[T.type_parameter(:U)]).returns(T::Array[T.type_parameter(:U)]) }
  sig {
    type_parameters(:U, :V).params(
      _arg0: T::Module[T.type_parameter(:U)],
      _arg2: T.proc.params(node: T.type_parameter(:U)).returns(T.type_parameter(:V)),
    ).returns(T::Array[T.type_parameter(:V)])
  }
  def grep(*_arg0, **_arg1, &_arg2); end

  sig { params(_arg0: T.anything, _arg1: T.anything, _arg2: T.nilable(Proc)).returns(Integer) }
  def length(*_arg0, **_arg1, &_arg2); end
end

module RuboCop::AST::ConditionalNode
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def condition; end
end

class RuboCop::AST::ConstNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Constant) }
  def loc; end
end

module RuboCop::AST::ConstantNode
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def namespace; end

  sig { returns(Symbol) }
  def short_name; end
end

class RuboCop::AST::DefNode < ::RuboCop::AST::Node
  sig { returns(RuboCop::AST::ArgsNode) }
  def arguments; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { returns(T::Boolean) }
  def endless?; end

  sig { override.returns(::Parser::Source::Map::MethodDefinition) }
  def loc; end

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

class RuboCop::AST::DstrNode < ::RuboCop::AST::StrNode
  sig { override.returns(T.any(::Parser::Source::Map::Collection, ::Parser::Source::Map::Heredoc)) }
  def loc; end
end

module RuboCop::AST::Ext::Range
  sig { returns(T::Boolean) }
  def begins_its_line?; end

  sig { params(other: T.any(::Parser::Source::Range, ::Parser::Source::Comment, RuboCop::AST::Node)).returns(T::Boolean) }
  def same_line?(other); end
end

module RuboCop::AST::HashElementNode
  sig { returns(RuboCop::AST::Node) }
  def key; end

  sig { returns(RuboCop::AST::Node) }
  def value; end
end

class RuboCop::AST::HashNode < ::RuboCop::AST::Node
  sig { returns(T::Boolean) }
  def braces?; end

  sig { params(block: T.proc.params(key: RuboCop::AST::Node, value: RuboCop::AST::Node).void).returns(T.self_type) }
  sig { returns(T::Enumerator[RuboCop::AST::PairNode]) }
  def each_pair(&block); end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def keys; end

  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end

  sig { returns(T::Array[RuboCop::AST::PairNode]) }
  def pairs; end

  sig { returns(T::Array[RuboCop::AST::Node]) }
  def values; end
end

class RuboCop::AST::IfNode < ::RuboCop::AST::Node
  sig { returns(T::Array[T.nilable(RuboCop::AST::Node)]) }
  def branches; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def else_branch; end

  sig { returns(T::Boolean) }
  def elsif?; end

  sig { returns(T::Boolean) }
  def if?; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def if_branch; end

  sig { override.returns(T.any(::Parser::Source::Map::Condition, ::Parser::Source::Map::Keyword, ::Parser::Source::Map::Ternary)) }
  def loc; end

  sig { override.returns(T::Boolean) }
  def modifier_form?; end

  sig { returns(T::Boolean) }
  def ternary?; end

  sig { returns(T::Boolean) }
  def unless?; end
end

class RuboCop::AST::IndexNode < ::RuboCop::AST::Node
  sig { override.returns(Symbol) }
  def method_name; end
end

class RuboCop::AST::IntNode < ::RuboCop::AST::Node
  sig { override.returns(Integer) }
  def value; end
end

class RuboCop::AST::LambdaNode < ::RuboCop::AST::Node
  sig { override.returns(Symbol) }
  def method_name; end

  sig { override.returns(NilClass) }
  def receiver; end
end

module RuboCop::AST::MethodDispatchNode
  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(T::Boolean)) }
  def adjacent_def_modifier?(param0 = nil); end

  sig { returns(T::Boolean) }
  def assignment?; end

  sig { returns(T.nilable(T::Boolean)) }
  def bare_access_modifier?; end

  sig { returns(T.nilable(RuboCop::AST::BlockNode)) }
  def block_node; end

  sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
  def def_modifier?(node = nil); end

  sig { returns(T::Boolean) }
  def dot?; end

  sig { returns(Symbol) }
  def method_name; end

  sig { returns(T.nilable(T::Boolean)) }
  def non_bare_access_modifier?; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def receiver; end

  sig { returns(T::Boolean) }
  def safe_navigation?; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def selector; end

  sig { override.returns(T.nilable(T::Boolean)) }
  def self_receiver?; end
end

module RuboCop::AST::MethodIdentifierPredicates
  sig { returns(T::Boolean) }
  def assignment_method?; end

  sig { params(name: T.any(String, Symbol)).returns(T::Boolean) }
  def method?(name); end

  sig { returns(T::Boolean) }
  def operator_method?; end
end

class RuboCop::AST::ModuleNode < ::RuboCop::AST::Node
  sig { returns(RuboCop::AST::ConstNode) }
  def identifier; end

  sig { override.returns(::Parser::Source::Map::Definition) }
  def loc; end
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

  sig { override.params(types: Symbol, block: T.proc.params(node: RuboCop::AST::Node).returns(T.anything)).returns(T::Boolean) }
  def any_descendant?(*types, &block); end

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
  def assignment?; end

  sig { returns(T::Boolean) }
  def back_ref_type?; end

  sig { returns(T::Boolean) }
  def basic_literal?; end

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

  sig { returns(T.nilable(T::Boolean)) }
  def chained?; end

  sig { override.returns(T::Array[T.nilable(T.any(Complex, Float, Integer, Rational, RuboCop::AST::Node, String, Symbol))]) }
  def children; end

  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(T::Boolean)) }
  def class_constructor?(param0 = nil); end

  sig { returns(T::Boolean) }
  def class_type?; end

  sig { returns(T::Boolean) }
  def complex_type?; end

  sig { returns(T::Boolean) }
  def conditional?; end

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

  sig { returns(Integer) }
  def first_line; end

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

  sig { returns(Integer) }
  def last_line; end

  sig { returns(T.nilable(T.any(Integer, RuboCop::AST::Node, Symbol))) }
  def left_sibling; end

  sig { returns(T::Boolean) }
  def literal?; end

  sig { params(which_loc: Symbol).returns(T::Boolean) }
  def loc?(which_loc); end

  sig { params(which_loc: Symbol, str: String).returns(T::Boolean) }
  def loc_is?(which_loc, str); end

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

  sig { returns(T::Array[T.nilable(T.any(Complex, Float, Integer, Rational, RuboCop::AST::Node, String, Symbol))]) }
  def node_parts; end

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
  def operator_keyword?; end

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

  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
  def receiver(param0 = nil); end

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

  sig { returns(T.nilable(T.any(Integer, RuboCop::AST::Node, Symbol))) }
  def right_sibling; end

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

  sig { override.returns(Symbol) }
  def type; end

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
  def variable?; end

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

class RuboCop::AST::NodeLayout
  sig { params(index: Integer).returns(T::Array[T.any(Symbol, T::Class[T.anything])]) }
  def kinds(index); end

  sig { params(type: T.nilable(Symbol)).returns(T.nilable(RuboCop::AST::NodeLayout)) }
  def self.of(type); end
end

class RuboCop::AST::NodePattern
  sig { returns(RuboCop::AST::NodePattern::Node) }
  def ast; end

  sig { returns(T.nilable(Thread::Backtrace::Location)) }
  def definition_location; end

  sig { params(_arg0: T.anything, _arg1: T.anything, _arg2: T.nilable(Proc)).returns(Integer) }
  def positional_parameters(*_arg0, **_arg1, &_arg2); end
end

module RuboCop::AST::NodePattern::Macros
  sig { params(method_name: Symbol, pattern_str: String, keyword_defaults: T.anything).returns(Symbol) }
  def def_node_matcher(method_name, pattern_str, **keyword_defaults); end

  sig { params(method_name: Symbol, pattern_str: String, keyword_defaults: T.anything).returns(Symbol) }
  def def_node_search(method_name, pattern_str, **keyword_defaults); end
end

class RuboCop::AST::NodePattern::Node < ::Parser::AST::Node
  sig { returns(T.any(Integer, T::Range[Numeric])) }
  def arity; end

  sig { returns(T::Range[Numeric]) }
  def arity_range; end

  sig { returns(T.nilable(T.any(Numeric, Regexp, RuboCop::AST::NodePattern::Node, String, Symbol))) }
  def child; end

  sig { override.returns(T::Array[T.any(Numeric, Regexp, RuboCop::AST::NodePattern::Node, String, Symbol)]) }
  def children; end

  sig { returns(T::Array[RuboCop::AST::NodePattern::Node]) }
  def children_nodes; end

  sig { override.returns(Symbol) }
  def type; end
end

class RuboCop::AST::PairNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Operator) }
  def loc; end
end

module RuboCop::AST::ParameterizedNode
  sig { returns(T::Boolean) }
  def arguments?; end

  sig { returns(T::Boolean) }
  def block_argument?; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def first_argument; end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def last_argument; end

  sig { returns(T::Boolean) }
  def parenthesized?; end
end

module RuboCop::AST::ParameterizedNode::RestArguments
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def arguments; end

  sig { override.returns(T::Boolean) }
  def arguments?; end

  sig { override.returns(T.nilable(RuboCop::AST::Node)) }
  def first_argument; end

  sig { override.returns(T.nilable(RuboCop::AST::Node)) }
  def last_argument; end
end

class RuboCop::AST::ProcessedSource
  sig { params(args: T.any(Integer, T::Range[Integer])).returns(T.nilable(T.any(String, T::Array[String]))) }
  def [](*args); end

  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def ast; end

  sig { returns(::Parser::Source::Buffer) }
  def buffer; end

  sig { params(line: Integer).returns(T.nilable(::Parser::Source::Comment)) }
  def comment_at_line(line); end

  sig { returns(T::Array[::Parser::Source::Comment]) }
  def comments; end

  sig { params(source_range: ::Parser::Source::Range).returns(T::Boolean) }
  def contains_comment?(source_range); end

  sig { params(line_range: T::Range[Integer], block: T.proc.params(comment: ::Parser::Source::Comment).void).void }
  sig { params(line_range: T::Range[Integer]).returns(T::Enumerator[::Parser::Source::Comment]) }
  def each_comment_in_lines(line_range, &block); end

  sig { returns(String) }
  def file_path; end

  sig { returns(T::Array[String]) }
  def lines; end
end

class RuboCop::AST::RegexpNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end

  sig { returns(RuboCop::AST::Node) }
  def regopt; end
end

class RuboCop::AST::SelfClassNode < ::RuboCop::AST::Node
  sig { returns(T.nilable(RuboCop::AST::Node)) }
  def body; end

  sig { override.returns(::Parser::Source::Map::Definition) }
  def loc; end
end

class RuboCop::AST::SendNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Send) }
  def loc; end

  sig { override.returns(T::Boolean) }
  def send_type?; end
end

module RuboCop::AST::Sexp
  sig { params(type: Symbol, children: T.anything).returns(RuboCop::AST::Node) }
  def s(type, *children); end
end

class RuboCop::AST::StrNode < ::RuboCop::AST::Node
  sig { returns(T::Boolean) }
  def heredoc?; end

  sig { override.returns(T.nilable(T.any(RuboCop::AST::Node, String))) }
  def value; end
end

class RuboCop::AST::SuperNode < ::RuboCop::AST::Node
  sig { returns(T::Array[RuboCop::AST::Node]) }
  def arguments; end

  sig { override.returns(::Parser::Source::Map::Keyword) }
  def loc; end
end

class RuboCop::AST::SymbolNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Collection) }
  def loc; end

  sig { override.returns(Symbol) }
  def value; end
end

class RuboCop::AST::VarNode < ::RuboCop::AST::Node
  sig { override.returns(::Parser::Source::Map::Variable) }
  def loc; end

  sig { returns(Symbol) }
  def name; end
end
