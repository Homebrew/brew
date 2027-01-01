# typed: strict
# frozen_string_literal: true

require "rubocop"
require "rubocops/shared/helper_functions/arguments"
require "rubocops/shared/helper_functions/blocks"
require "rubocops/shared/helper_functions/calls"
require "rubocops/shared/helper_functions/source"

module RuboCop
  module Cop
    # Helper functions for cops.
    # @requires_ancestor: RuboCop::Cop::Base
    module HelperFunctions
      include RangeHelp

      @processed_source = T.let(nil, T.nilable(RuboCop::ProcessedSource))
      @descendant_send_nodes = T.let(
        {}.compare_by_identity,
        T::Hash[RuboCop::AST::Node, T::Array[RuboCop::AST::SendNode]],
      )
      @descendant_send_nodes_by_method_name = T.let(
        {}.compare_by_identity,
        T::Hash[RuboCop::AST::Node, T::Hash[Symbol, T::Array[RuboCop::AST::SendNode]]],
      )

      sig {
        params(processed_source: RuboCop::ProcessedSource, node: RuboCop::AST::Node)
          .returns(T::Array[RuboCop::AST::SendNode])
      }
      def self.descendant_send_nodes(processed_source, node)
        unless @processed_source.equal?(processed_source)
          @processed_source = processed_source
          @descendant_send_nodes.clear
          @descendant_send_nodes_by_method_name.clear
        end

        @descendant_send_nodes[node] ||= node.each_descendant(:send).grep(RuboCop::AST::SendNode)
      end

      sig {
        params(processed_source: RuboCop::ProcessedSource, node: RuboCop::AST::Node)
          .returns(T::Hash[Symbol, T::Array[RuboCop::AST::SendNode]])
      }
      def self.descendant_send_nodes_by_method_name(processed_source, node)
        descendant_send_nodes(processed_source, node)
        @descendant_send_nodes_by_method_name[node] ||=
          @descendant_send_nodes.fetch(node).group_by(&:method_name)
      end

      # Find CONSTANTs in the source.
      # If block given, yield matching nodes.
      sig {
        params(
          node:       T.nilable(RuboCop::AST::Node),
          const_name: String,
          _block:     T.nilable(T.proc.params(const: RuboCop::AST::Node).void),
        ).returns(T.anything)
      }
      def find_const(node, const_name, &_block)
        return if node.nil?

        node.each_descendant(:const) do |const_node|
          next if const_node.const_name != const_name

          @offensive_node = const_node
          yield const_node if block_given?
          return true
        end
        nil
      end

      # Checks for precedence; returns the first pair of precedence-violating nodes.
      sig {
        params(first_nodes: T::Array[RuboCop::AST::Node], next_nodes: T::Array[RuboCop::AST::Node])
          .returns(T.nilable([RuboCop::AST::Node, RuboCop::AST::Node]))
      }
      def check_precedence(first_nodes, next_nodes)
        next_nodes.each do |each_next_node|
          first_nodes.each do |each_first_node|
            return [each_first_node, each_next_node] if component_precedes?(each_first_node, each_next_node)
          end
        end
        nil
      end

      # If first node does not precede next_node, sets appropriate instance variables for reporting.
      sig { params(first_node: RuboCop::AST::Node, next_node: RuboCop::AST::Node).returns(T::Boolean) }
      def component_precedes?(first_node, next_node)
        return false if line_number(first_node) < line_number(next_node)

        @offensive_node = first_node
        true
      end

      # Check if negation is present in the given node.
      sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
      def expression_negated?(node)
        parent = node.parent
        return false unless parent&.send_type?
        return false unless format_component(parent).equal?(:!)

        !!offending_node(parent)
      end

      # Returns the class node's name, or nil if not a class node.
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(String)) }
      def class_name(node)
        @offensive_node = node
        node.const_name
      end

      # Returns the method name for a def node.
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(Symbol)) }
      def method_name(node)
        node.method_name if node.is_a?(RuboCop::AST::DefNode) && node.def_type?
      end

      # Returns printable component name.
      sig { params(component_node: RuboCop::AST::Node).returns(T.nilable(Symbol)) }
      def format_component(component_node)
        if component_node.is_a?(RuboCop::AST::SendNode) || component_node.is_a?(RuboCop::AST::BlockNode)
          component_node.method_name
        elsif component_node.def_type?
          method_name(component_node)
        end
      end
    end
  end
end
