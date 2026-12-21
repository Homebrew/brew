# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    # This module reads `depends_on` stanzas in both formulae and casks.
    module DependsOnHelper
      extend NodePattern::Macros

      sig { params(node: RuboCop::AST::SendNode).returns(T.nilable(Symbol)) }
      def required_os(node)
        return :macos if macos_depends_on?(node)

        :linux if linux_depends_on?(node)
      end

      sig { params(node: RuboCop::AST::SendNode).returns(T::Array[RuboCop::AST::PairNode]) }
      def depends_on_pairs(node)
        node.arguments.select(&:hash_type?).flat_map(&:pairs)
      end

      sig { params(pair: RuboCop::AST::PairNode).returns(T.nilable(Symbol)) }
      def symbol_key(pair)
        key = pair.key
        return unless key.sym_type?

        key.value
      end

      def_node_matcher :macos_depends_on?, <<~PATTERN
        (send nil? :depends_on {(sym :macos) (hash <(pair (sym {:macos :maximum_macos}) _) ...>)} ...)
      PATTERN

      def_node_matcher :linux_depends_on?, <<~PATTERN
        (send nil? :depends_on {(sym :linux) (hash <(pair (sym :linux) _) ...>)} ...)
      PATTERN
    end
  end
end
