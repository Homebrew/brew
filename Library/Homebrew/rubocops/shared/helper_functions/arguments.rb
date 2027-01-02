# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module HelperFunctions
      # To compare node with appropriate Ruby variable.
      sig { params(node: T.nilable(RuboCop::AST::Node), var: Object).returns(T::Boolean) }
      def node_equals?(node, var)
        return false unless node

        case var
        when Array
          return false if !node.array_type? || node.children.size != var.size

          node.child_nodes.zip(var).all? { |child, value| node_equals?(child, value) }
        when Hash
          return false if !node.hash_type? || node.children.size != var.size

          node.child_nodes.zip(var.to_a).all? do |pair, (key, value)|
            pair.is_a?(RuboCop::AST::PairNode) && node_equals?(pair.key, key) && node_equals?(pair.value, value)
          end
        when true then node.true_type?
        when false then node.false_type?
        when nil then node.nil_type?
        else node.is_a?(RuboCop::AST::BasicLiteralNode) && var.eql?(node.value)
        end
      end

      # Returns the key of a hash pair if it is a symbol.
      sig { params(pair: RuboCop::AST::PairNode).returns(T.nilable(Symbol)) }
      def symbol_key(pair)
        key = pair.key
        key.value if key.is_a?(RuboCop::AST::SymbolNode)
      end

      # Returns the array of arguments of the method_node.
      sig { params(method_node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::Node]) }
      def parameters(method_node)
        case method_node
        when RuboCop::AST::SendNode then method_node.arguments
        when RuboCop::AST::BlockNode then method_node.argument_list
        else []
        end
      end

      # Returns true if the given parameters are present in method call
      # and sets the method call as the offending node.
      # Params can be string, symbol, array, hash, matching regex.
      sig { params(method_node: RuboCop::AST::Node, params: T::Array[Object]).returns(T::Boolean) }
      def parameters_passed?(method_node, params)
        method_params = parameters(method_node)
        @offensive_node = method_node
        params.all? do |given_param|
          method_params.any? do |method_param|
            if given_param.instance_of?(Regexp)
              regex_match_group(method_param, given_param)
            else
              node_equals?(method_param, given_param)
            end
          end
        end
      end
    end
  end
end
