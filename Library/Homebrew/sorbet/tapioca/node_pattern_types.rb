# typed: strict
# frozen_string_literal: true

require "rubocop-ast"

module Homebrew
  module Tapioca
    # Infers the types of the values that go into and come out of a RuboCop node pattern.
    #
    # @see https://docs.rubocop.org/rubocop-ast/node_pattern.html
    class NodePatternTypes
      PatternNode = T.type_alias { ::RuboCop::AST::NodePattern::Node }
      Type = T.type_alias { T::Types::Base }

      # No node type has a layout that describes more children than this, e.g. `defs: "node Symbol node node?"`.
      MAX_LAYOUT_CHILDREN = 4

      # The type of a node that matches the pattern.
      sig { returns(Type) }
      attr_reader :match

      # The types of the captures (`$`), in the order that they are returned or yielded.
      sig { returns(T::Array[Type]) }
      attr_reader :captures

      # The types of the arguments that each positional (`%1`) or named (`%name`) parameter takes.
      sig { returns(T::Hash[T.any(Integer, String), Type]) }
      attr_reader :parameters

      sig { params(pattern: ::RuboCop::AST::NodePattern).void }
      def initialize(pattern)
        node = T::Utils.coerce(::RuboCop::AST::Node)
        @parameters = T.let({}, T::Hash[T.any(Integer, String), Type])
        @match = T.let(narrow(pattern.ast, node), Type)
        @captures = T.let(captures_in(pattern.ast, node), T::Array[Type])
        # Parameters are compared with `===`, so they can also be one of these rather than a value to match.
        matchers = T::Utils.coerce(
          T.any(Proc, Regexp, T::Module[T.anything], T::Range[T.anything], T::Set[T.anything]),
        )
        numeric = T::Utils.coerce(Numeric)
        @parameters.transform_values! do |type|
          types = [type, matchers]
          # Numbers of different classes can be equal, e.g. `1.0 === 1`.
          types << numeric if T::Types::Union.new([type]).types.any? { |member| member.subtype_of?(numeric) }
          union(types)
        end
        # The method takes every parameter up to the highest that the pattern uses.
        (1..pattern.positional_parameters).each { |index| @parameters[index] ||= T::Utils.coerce(T.anything) }
      end

      private

      # Returns the types of the captures in a term that is matched against values of the given type.
      sig { params(term: PatternNode, type: Type).returns(T::Array[Type]) }
      def captures_in(term, type)
        case term.type
        when :capture
          # Only `$...` and `$<...>` match a variable number of values, which they capture as an array.
          captured = if term.arity == 1
            narrow(term.children_nodes.fetch(0), type)
          else
            T::Types::TypedArray.new(type)
          end
          [captured, *captures_in(term.children_nodes.fetch(0), type)]
        when :positional_parameter, :named_parameter
          # `%0` is the node that the pattern is matched against rather than a parameter.
          parameter = term.child
          if parameter.is_a?(String) || (parameter.is_a?(Integer) && parameter.positive?)
            @parameters[parameter] = union([*@parameters[parameter], type])
          end
          []
        when :sequence
          sequence_captures(term)
        when :union
          # Every branch has the same number of captures but only one of the branches matches.
          term.children_nodes.map { |branch| captures_in(branch, type) }.transpose.map { |types| union(types) }
        when :repetition
          captures_in(term.children_nodes.fetch(0), type).map { |captured| T::Types::TypedArray.new(captured) }
        when :ascend
          captures_in(term.children_nodes.fetch(0), T::Utils.coerce(::RuboCop::AST::Node))
        when :negation
          # A term that does not match can leave its captures unset or holding values that it rejected.
          captures_in(term.children_nodes.fetch(0), type).map { T::Utils.coerce(T.anything) }
        when :descend, :function_call, :predicate
          term.children_nodes.flat_map { |child| captures_in(child, T::Utils.coerce(T.anything)) }
        else
          term.children_nodes.flat_map { |child| captures_in(child, type) }
        end
      end

      sig { params(term: PatternNode).returns(T::Array[Type]) }
      def sequence_captures(term)
        terms = term.children_nodes
        head = terms.fetch(0)
        layouts = node_types(head).map { |node_type| ::RuboCop::AST::NodeLayout.of(node_type) }
        # The head is matched against the type of the node rather than the node.
        captures = captures_in(head, T::Utils.coerce(Symbol))

        # Terms before this one may match a variable number of children, so consider each that it could match.
        first = last = T.let(0, Numeric)
        terms.drop(1).each do |child|
          last += child.arity_range.end
          kinds = (first...last).first(MAX_LAYOUT_CHILDREN).grep(Integer).flat_map do |index|
            layouts.flat_map { |layout| layout ? layout.kinds(index) : T::Utils.coerce(T.anything) }
          end
          first += child.arity_range.begin
          # The only kind that is not a class is `:node`.
          classes = kinds.map { |kind| kind.is_a?(Symbol) ? ::RuboCop::AST::Node : kind }
          captures.concat(captures_in(child, union(classes)))
        end
        captures
      end

      # Returns the type of the values of the given type that a term matches.
      sig { params(term: PatternNode, type: Type).returns(Type) }
      def narrow(term, type)
        case term.type
        when :capture then narrow(term.children_nodes.fetch(0), type)
        when :node_type
          # At the head of a sequence, this matches the type of the node.
          return type if type == T::Utils.coerce(Symbol)

          node_class(term)
        when :sequence then node_class(term.children_nodes.fetch(0))
        when :symbol, :string then T::Utils.coerce(term.child.class)
        when :number
          # Numbers of different classes can be equal, e.g. `1 === 1.0`.
          numeric = T::Utils.coerce(Numeric)
          type.subtype_of?(numeric) ? type : numeric
        when :union, :set then union(term.children_nodes.map { |child| narrow(child, type) })
        when :intersection then term.children_nodes.reduce(type) { |narrowed, child| narrow(child, narrowed) }
        when :negation then (nil_check?(term.children_nodes.fetch(0)) && T::Utils.unwrap_nilable(type)) || type
        else
          nil_check?(term) ? T::Utils.coerce(NilClass) : type
        end
      end

      sig { params(term: PatternNode).returns(T::Boolean) }
      def nil_check?(term)
        [term.type, term.child] == [:predicate, :nil?]
      end

      sig { params(term: PatternNode).returns(Type) }
      def node_class(term)
        union(node_types(term).map do |type|
          ::RuboCop::AST::BuilderExtensions::NODE_MAP.fetch(type, ::RuboCop::AST::Node)
        end)
      end

      # Returns the types of node that a term or the head of a sequence stands for, with `nil` for an unknown type.
      sig { params(term: PatternNode).returns(T::Array[T.nilable(Symbol)]) }
      def node_types(term)
        case term.type
        when :union
          term.children_nodes.flat_map { |child| node_types(child) }
        when :node_type
          type = term.child.to_s.tr("-", "_").to_sym
          members = ::RuboCop::AST::Node::GROUP_FOR_TYPE.filter_map { |member, group| member if group == type }
          members.empty? ? [type] : members
        else
          [nil]
        end
      end

      # Returns a union without the types that another of its types already includes.
      sig { params(types: T::Array[T.any(Type, T::Module[T.anything])]).returns(Type) }
      def union(types)
        types = T::Types::Union.new(types).types
        T::Types::Union.new(types.reject do |type|
          types.any? { |other| type != other && type.subtype_of?(other) }
        end)
      end
    end
  end
end
