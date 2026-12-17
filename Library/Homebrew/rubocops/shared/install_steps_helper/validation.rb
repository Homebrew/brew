# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      sig {
        params(
          block_node:      T.nilable(RuboCop::AST::BlockNode),
          allowed_methods: T::Array[Symbol],
        ).returns(T.nilable(RuboCop::AST::Node))
      }
      def install_step_block_offense_node(block_node, allowed_methods: ALLOWED_STEP_METHODS)
        return if block_node.nil?
        return if (body = block_node.body).nil?

        direct_nodes = body.begin_type? ? body.child_nodes : [body]
        direct_nodes.each do |node|
          offense_node = install_step_offense_node(node, allowed_methods)
          return offense_node if offense_node
        end

        nil
      end

      private

      sig {
        params(
          node:            RuboCop::AST::Node,
          allowed_methods: T::Array[Symbol],
        ).returns(T.nilable(RuboCop::AST::Node))
      }
      def install_step_offense_node(node, allowed_methods)
        if node.block_type?
          block_node = T.cast(node, RuboCop::AST::BlockNode)
          send_node = block_node.send_node
          return node if send_node.receiver.present? || !STEP_SCOPE_METHODS.include?(send_node.method_name)
          return node unless allowed_methods.include?(send_node.method_name)

          invalid_argument = invalid_step_argument_node(send_node)
          return invalid_argument if invalid_argument

          direct_install_step_nodes(block_node.body).each do |child|
            offense_node = install_step_offense_node(child, allowed_methods)
            return offense_node if offense_node
          end
          return
        end
        return node unless node.send_type?

        send_node = T.cast(node, RuboCop::AST::SendNode)
        return node if send_node.receiver.present? || !allowed_methods.include?(send_node.method_name)
        return node if STEP_SCOPE_METHODS.include?(send_node.method_name)

        invalid_step_argument_node(send_node)
      end

      sig { params(send_node: RuboCop::AST::SendNode).returns(T.nilable(RuboCop::AST::Node)) }
      def invalid_step_argument_node(send_node)
        invalid_argument_node = send_node.each_descendant.find do |descendant|
          !allowed_step_argument_node?(descendant)
        end
        T.cast(invalid_argument_node, T.nilable(RuboCop::AST::Node))
      end
      sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
      def allowed_step_argument_node?(node)
        return true if node.false_type? || node.true_type?
        return true if ALLOWED_STEP_ARGUMENT_NODE_TYPES.include?(node.type)

        allowed_step_template_node?(node)
      end

      sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
      def allowed_step_template_node?(node)
        if node.begin_type?
          return false if node.child_nodes.length != 1

          return allowed_step_template_node?(node.child_nodes.first)
        end
        return false unless node.send_type?

        send_node = T.cast(node, RuboCop::AST::SendNode)
        return false if send_node.arguments.present?
        if send_node.receiver.nil?
          return [:arch, :formula_name, :name, :token, :version].include?(send_node.method_name)
        end

        return false unless (receiver = send_node.receiver)&.send_type?

        receiver_node = T.cast(receiver, RuboCop::AST::SendNode)
        return false if receiver_node.receiver.present?
        return false if receiver_node.arguments.present?
        return false if receiver_node.method_name != :version

        [:major, :major_minor].include?(send_node.method_name)
      end
    end
  end
end
