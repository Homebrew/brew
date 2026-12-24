# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    class FormulaCop
      # Yields to block each `depends_on` node for dependency_name.
      #
      # @param dependency_name dependency's name
      sig {
        params(
          dependency_name: T.any(String, Symbol),
          types:           Symbol,
          _block:          T.proc.params(method: RuboCop::AST::SendNode).void,
        ).void
      }
      def audit_depends_on(dependency_name, *types, &_block)
        return if @body.nil?

        types = [:any] if types.empty?
        dependency_nodes = find_every_method_call_by_name(@body, :depends_on)
        dependency_nodes.each do |node|
          next if types.none? { |type| depends_on_name_type?(node, dependency_name, type) }

          offending_node(node)
          yield node
        end
      end

      # Returns if the formula depends on dependency_name.
      #
      # @param dependency_name dependency's name
      sig { params(dependency_name: T.any(String, Symbol), types: Symbol).returns(T::Boolean) }
      def depends_on?(dependency_name, *types)
        audit_depends_on(dependency_name, *types) do
          return true
        end
        false
      end

      # Returns true if given dependency name and dependency type exist in given dependency method call node.
      sig {
        params(
          node: RuboCop::AST::Node, name: T.nilable(T.any(String, Symbol)), type: Symbol,
        ).returns(
          T::Boolean,
        )
      }
      def depends_on_name_type?(node, name = nil, type = :required)
        name_match = !name # Match only by type when name is nil

        case type
        when :required
          type_match = required_dependency?(node)
          name_match ||= required_dependency_name?(node, name) if type_match
        when :build, :test, :optional, :recommended
          type_match = dependency_type_hash_match?(node, type)
          name_match ||= dependency_name_hash_match?(node, name) if type_match
        when :any
          type_match = true
          name_match ||= required_dependency_name?(node, name)
          name_match ||= dependency_name_hash_match?(node, name)
        else
          type_match = false
        end

        @offensive_node = node if type_match || name_match
        (type_match && name_match) || false
      end

      def_node_search :required_dependency?, <<~EOS
        (send nil? :depends_on ({str sym} _))
      EOS

      def_node_search :required_dependency_name?, <<~EOS
        (send nil? :depends_on ({str sym} %1))
      EOS

      def_node_search :dependency_type_hash_match?, <<~EOS
        (hash (pair ({str sym} _) {({str sym} %1) (array <({str sym} %1) ...>)}))
      EOS

      def_node_search :dependency_name_hash_match?, <<~EOS
        (hash (pair ({str sym} %1) (...)))
      EOS
    end
  end
end
