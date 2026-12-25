# typed: strict
# frozen_string_literal: true

require "bundler"
require "tapioca/dsl"

require "sorbet/tapioca/compilers/rubocop"

module NodePatternFixture
  extend RuboCop::AST::NodePattern::Macros

  def_node_matcher :predicate?, "(send nil? :foo)"
  def_node_matcher :one_capture, "(send nil? %1 (str $_))"
  def_node_matcher :many_captures, "(send $_ :foo %name $...)"
  def_node_matcher :keyword_default, "(send $_ %name %other)", name: :foo
  def_node_matcher :skipped_parameter, "(send nil? %2)"
  def_node_search :search_predicate?, "(sym $_)"
  def_node_search :search, "(send nil? :foo)"
  def_node_search :search_captures, "$(send nil? $_)"
end

RSpec.describe Tapioca::Compilers::RuboCop do
  describe "::gather_constants" do
    it "finds a module that defines node patterns" do
      expect(described_class.gather_constants).to include(NodePatternFixture)
    end

    it "skips an anonymous module" do
      anonymous = Module.new
      RuboCop::AST::NodePattern.new("(send nil? :foo)").def_node_matcher(anonymous, :predicate?)

      expect(described_class.gather_constants).not_to include(anonymous)
    end
  end

  # Specs and cops rely on the source location to find out where a matcher is defined.
  it "keeps the source location of the methods that it records" do
    expect(NodePatternFixture.instance_method(:predicate?).source_location&.first).to eq(__FILE__)
  end

  it "generates exact signatures for each kind of node pattern" do
    file = RBI::File.new(strictness: "strong")
    pipeline = Tapioca::Dsl::Pipeline.new(requested_constants: [], requested_compilers: [described_class])
    described_class.new(pipeline, file.root, NodePatternFixture).decorate

    expect(Tapioca::DEFAULT_RBI_FORMATTER.print_file(file)).to eq <<~RBI
      # typed: strong

      module NodePatternFixture
        sig { params(node: ::RuboCop::AST::Node, other: T.any(Proc, Regexp, RuboCop::AST::Node, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything]), name: T.any(Proc, Regexp, Symbol, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything])).returns(T.nilable(RuboCop::AST::Node)) }
        def keyword_default(node, other:, name: T.unsafe(nil)); end

        sig { params(node: ::RuboCop::AST::Node, name: T.any(Proc, Regexp, RuboCop::AST::Node, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything])).returns(T.nilable([T.nilable(RuboCop::AST::Node), T::Array[RuboCop::AST::Node]])) }
        sig { type_parameters(:U).params(node: ::RuboCop::AST::Node, name: T.any(Proc, Regexp, RuboCop::AST::Node, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything]), block: T.proc.params(arg0: T.nilable(RuboCop::AST::Node), arg1: T::Array[RuboCop::AST::Node]).returns(T.type_parameter(:U))).returns(T.nilable(T.type_parameter(:U))) }
        def many_captures(node, name:, &block); end

        sig { params(node: ::RuboCop::AST::Node, param1: T.any(Proc, Regexp, Symbol, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything])).returns(T.nilable(String)) }
        sig { type_parameters(:U).params(node: ::RuboCop::AST::Node, param1: T.any(Proc, Regexp, Symbol, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything]), block: T.proc.params(arg0: String).returns(T.type_parameter(:U))).returns(T.nilable(T.type_parameter(:U))) }
        def one_capture(node, param1, &block); end

        sig { params(node: ::RuboCop::AST::Node).returns(T.nilable(TrueClass)) }
        sig { type_parameters(:U).params(node: ::RuboCop::AST::Node, block: T.proc.returns(T.type_parameter(:U))).returns(T.nilable(T.type_parameter(:U))) }
        def predicate?(node, &block); end

        sig { params(node: ::RuboCop::AST::Node).returns(T::Enumerator[RuboCop::AST::SendNode]) }
        sig { params(node: ::RuboCop::AST::Node, block: T.proc.params(arg0: RuboCop::AST::SendNode).void).void }
        def search(node, &block); end

        sig { params(node: ::RuboCop::AST::Node).returns(T::Enumerator[[RuboCop::AST::SendNode, Symbol]]) }
        sig { params(node: ::RuboCop::AST::Node, block: T.proc.params(arg0: RuboCop::AST::SendNode, arg1: Symbol).void).void }
        def search_captures(node, &block); end

        sig { params(node: ::RuboCop::AST::Node).returns(T.nilable(TrueClass)) }
        def search_predicate?(node); end

        sig { params(node: ::RuboCop::AST::Node, param1: T.anything, param2: T.any(Proc, Regexp, Symbol, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything])).returns(T.nilable(TrueClass)) }
        sig { type_parameters(:U).params(node: ::RuboCop::AST::Node, param1: T.anything, param2: T.any(Proc, Regexp, Symbol, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything]), block: T.proc.returns(T.type_parameter(:U))).returns(T.nilable(T.type_parameter(:U))) }
        def skipped_parameter(node, param1, param2, &block); end
      end
    RBI
  end
end
