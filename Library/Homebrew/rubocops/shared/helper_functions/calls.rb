# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module HelperFunctions
      # Returns method_node matching method_name.
      sig { params(node: T.nilable(RuboCop::AST::Node), method_name: Symbol).returns(T.nilable(RuboCop::AST::Node)) }
      def find_node_method_by_name(node, method_name)
        return if node.nil?

        node.each_child_node(:send).grep(RuboCop::AST::SendNode).each do |method_node|
          next unless method_node.method?(method_name)

          @offensive_node = method_node
          return method_node
        end
        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Returns an array of method call nodes matching method_name inside node with depth first order (child nodes).
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: Symbol).returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_method_calls_by_name(node, method_name)
        return [] if node.nil?

        nodes = node.each_child_node(:send)
                    .grep(RuboCop::AST::SendNode)
                    .select { |method_node| method_name == method_node.method_name }

        # The top level node can be a method
        nodes << node if node.is_a?(RuboCop::AST::SendNode) && node.method?(method_name)

        nodes
      end

      # Returns an array of method call nodes matching method_name in every descendant of node.
      # Returns every method call if no method_name is passed.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: T.nilable(Symbol))
          .returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_every_method_call_by_name(node, method_name = nil)
        return [] if node.nil?
        return HelperFunctions.descendant_send_nodes(processed_source, node) if method_name.nil?

        HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node).fetch(method_name, [])
      end

      # Returns array of function call nodes matching func_name in every descendant of node.
      #
      # - matches function call: `foo(*args, **kwargs)`
      # - does not match method calls: `foo.bar(*args, **kwargs)`
      # - returns every function call if no func_name is passed
      sig {
        params(node: T.nilable(RuboCop::AST::Node), func_name: T.nilable(Symbol))
          .returns(T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)])
      }
      def find_every_func_call_by_name(node, func_name = nil)
        return [] if node.nil?

        nodes = if func_name.nil?
          HelperFunctions.descendant_send_nodes(processed_source, node)
        else
          HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node).fetch(func_name, [])
        end
        nodes.select { |func_node| func_node.receiver.nil? }
      end

      # Given a method_name and arguments, yields to a block with
      # matching method passed as a parameter to the block.
      sig {
        params(
          node:        T.nilable(RuboCop::AST::Node),
          method_name: Symbol,
          args:        Object,
          _block:      T.nilable(T.proc.params(method: RuboCop::AST::SendNode).void),
        ).returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_method_with_args(node, method_name, *args, &_block)
        methods = find_every_method_call_by_name(node, method_name)
        methods.each do |method|
          next unless parameters_passed?(method, args)
          return [] unless block_given?

          yield method
        end
      end

      # Matches a method with a receiver. Yields to a block with matching method node.
      #
      # ### Examples
      #
      # Match `Formula.factory(name)`.
      #
      # ```ruby
      # find_instance_method_call(node, "Formula", :factory)
      # ```
      #
      # Match `build.head?`.
      #
      # ```ruby
      # find_instance_method_call(node, :build, :head?)
      # ```
      sig {
        params(
          node:        T.nilable(RuboCop::AST::Node),
          instance:    T.any(String, Symbol),
          method_name: T.nilable(Symbol),
          _block:      T.nilable(T.proc.params(method: RuboCop::AST::SendNode).void),
        ).returns(T.anything)
      }
      def find_instance_method_call(node, instance, method_name, &_block)
        methods = find_every_method_call_by_name(node, method_name)
        methods.each do |method|
          next unless (receiver = method.receiver)
          next if receiver.const_name != instance &&
                  !(receiver.is_a?(RuboCop::AST::SendNode) && receiver.send_type? && receiver.method?(instance))

          @offensive_node = method
          return true unless block_given?

          yield method
        end
      end

      # Matches receiver part of method. Yields to a block with parent node of receiver.
      #
      # ### Example
      #
      # Match `ARGV.<whatever>()`.
      #
      # ```ruby
      # find_instance_call(node, "ARGV")
      # ```
      sig {
        params(
          node:   RuboCop::AST::Node,
          name:   String,
          _block: T.nilable(T.proc.params(method: RuboCop::AST::Node).void),
        ).returns(T.anything)
      }
      def find_instance_call(node, name, &_block)
        HelperFunctions.descendant_send_nodes(processed_source, node).each do |method_node|
          next unless (receiver = method_node.receiver)
          next if receiver.const_name != name &&
                  !(receiver.is_a?(RuboCop::AST::SendNode) && receiver.send_type? && receiver.method?(name))

          @offensive_node = receiver
          return true unless block_given?

          yield method_node
        end
      end
    end
  end
end
