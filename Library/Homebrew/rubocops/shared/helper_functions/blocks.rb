# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module HelperFunctions
      # Returns a block named block_name inside node.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), block_name: Symbol).returns(T.nilable(RuboCop::AST::BlockNode))
      }
      def find_block(node, block_name)
        return if node.nil?

        node.each_child_node(:block).grep(RuboCop::AST::BlockNode).each do |block_node|
          next unless block_node.method?(block_name)

          @offensive_node = block_node
          return block_node
        end
        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Returns an array of block nodes named block_name inside node.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), block_name: Symbol).returns(T::Array[RuboCop::AST::BlockNode])
      }
      def find_blocks(node, block_name)
        return [] if node.nil?

        node.each_child_node(:block)
            .grep(RuboCop::AST::BlockNode)
            .select { |block_node| block_name == block_node.method_name }
      end

      # Returns an array of block nodes of any depth below node in AST.
      # If a block is given then yields matching block node to the block!
      sig {
        params(
          node:       T.nilable(RuboCop::AST::Node),
          block_name: Symbol,
          _block:     T.nilable(T.proc.params(block: RuboCop::AST::BlockNode).void),
        ).returns(T::Array[RuboCop::AST::BlockNode])
      }
      def find_all_blocks(node, block_name, &_block)
        return [] if node.nil?

        blocks = node.each_descendant(:block)
                     .grep(RuboCop::AST::BlockNode)
                     .select { |block_node| block_name == block_node.method_name }
        return blocks unless block_given?

        blocks.each do |block_node|
          offending_node(block_node)
          yield block_node
        end
      end

      # Returns a method definition node with method_name.
      # Returns first method def if method_name is nil.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: T.nilable(Symbol))
          .returns(T.nilable(RuboCop::AST::Node))
      }
      def find_method_def(node, method_name = nil)
        return if node.nil?

        node.each_child_node(:def) do |def_node|
          def_method_name = method_name(def_node)
          next if method_name != def_method_name && method_name.present?

          @offensive_node = def_node
          return def_node
        end
        return if node.parent.nil?

        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Returns the statements in the body of a block or method.
      sig { params(body_node: T.nilable(RuboCop::AST::Node)).returns(T::Array[RuboCop::AST::Node]) }
      def body_children(body_node)
        return [] if body_node.nil?

        body_node.begin_type? ? body_node.child_nodes : [body_node]
      end

      # Check if a block method is called inside a block.
      sig { params(node: RuboCop::AST::BlockNode, method_name: Symbol).returns(T::Boolean) }
      def block_method_called_in_block?(node, method_name)
        node.body&.each_child_node(:block, :send) do |call_node|
          next unless call_node.is_a?(RuboCop::AST::MethodIdentifierPredicates)
          next unless call_node.method?(method_name)

          @offensive_node = call_node
          return true
        end
        false
      end

      # Check if method_name is called among the direct children nodes in the given node.
      # Check if the node itself is the method.
      sig { params(node: RuboCop::AST::Node, method_name: Symbol).returns(T::Boolean) }
      def method_called?(node, method_name)
        if node.is_a?(RuboCop::AST::SendNode) && node.method?(method_name)
          offending_node(node)
          return true
        end
        node.each_child_node(:send).grep(RuboCop::AST::SendNode).each do |call_node|
          next unless call_node.method?(method_name)

          offending_node(call_node)
          return true
        end
        false
      end

      # Check if method_name is called among every descendant node of given node.
      sig { params(node: RuboCop::AST::Node, method_name: Symbol).returns(T::Boolean) }
      def method_called_ever?(node, method_name)
        call_node = HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node)[method_name]&.first
        return false unless call_node

        @offensive_node = call_node
        true
      end
    end
  end
end
