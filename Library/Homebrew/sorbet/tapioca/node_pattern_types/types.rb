# typed: strict
# frozen_string_literal: true

module Homebrew
  module Tapioca
    class NodePatternTypes
      private

      # Returns the type of the values of the given type that a term matches.
      sig { params(term: PatternNode, type: Type).returns(Type) }
      def narrow(term, type)
        case term.type
        when :capture then narrow(term.child, type)
        when :node_type
          # At the head of a sequence, this matches the type of the node.
          return type if type == T::Utils.coerce(Symbol)

          node_class(term)
        when :sequence then node_class(term.child)
        when :symbol, :string then T::Utils.coerce(term.child.class)
        when :number
          # Numbers of different classes can be equal, e.g. `1 === 1.0`.
          numeric = T::Utils.coerce(Numeric)
          type.subtype_of?(numeric) ? type : numeric
        when :union, :set then union(term.children.map { |child| narrow(child, type) })
        when :intersection then term.children.reduce(type) { |narrowed, child| narrow(child, narrowed) }
        when :negation then (nil_check?(term.child) && T::Utils.unwrap_nilable(type)) || type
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
          term.children.flat_map { |child| node_types(child) }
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
