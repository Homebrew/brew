# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      # Read the stable version without evaluating the formula.
      sig { returns(T.nilable(String)) }
      def stable_version
        declarations = stable_declarations
        unless declarations.key?(:version)
          return stable_source(declarations[:url], keys: [:tag])&.version&.to_s.presence
        end

        call = declarations[:version]
        return unless call

        call.first_argument&.str_content.presence if call.arguments.one?
      end

      # Extract literal source details used to identify the proposed release.
      sig { params(call: T.nilable(SendNode), keys: T::Array[Symbol]).returns(T.nilable(URL)) }
      def stable_source(call = stable_declarations[:url], keys: [:tag, :revision])
        value = call&.first_argument&.str_content
        return if !call || value.blank?

        specs = {}
        if (options = call.arguments[1])
          return if call.arguments.length != 2 || !options.is_a?(RuboCop::AST::HashNode)

          return unless options.children.all? { |pair| pair.pair_type? && pair.key.sym_type? }

          keys.each do |key|
            pair = options.pairs.rfind { |entry| literal_value(entry.key) == key }
            next unless pair
            return nil unless pair.value.str_type?

            specs[key] = pair.value.str_content
          end
        end
        URL.new(value, specs)
      end

      sig { params(name: Symbol, value: T.any(Numeric, String, Symbol)).void }
      def replace_stable_stanza_value(name, value)
        replace_stanza_value(stable_stanza(name), value)
      end

      sig { params(name: Symbol, key: Symbol, value: T.any(Numeric, String, Symbol)).void }
      def replace_stable_stanza_hash_value(name, key, value)
        replace_stanza_hash_value(stable_stanza(name), key, value)
      end

      sig { params(name: Symbol).returns(T::Boolean) }
      def stable_stanza?(name)
        matching_stanzas(stable_children, name).present?
      end

      sig { params(name: Symbol).void }
      def remove_stable_stanza(name)
        remove_stanza_node(stable_stanza(name))
      end

      sig { params(name: Symbol).void }
      def remove_stable_stanzas(name)
        stanza_nodes = matching_stanzas(stable_children, name)
        raise "Could not find '#{name}' stanza!" if stanza_nodes.empty?

        stanza_nodes.each { |stanza_node| remove_stanza_node(stanza_node) }
      end

      sig {
        params(
          after_name:  Symbol,
          new_stanzas: T::Array[[Symbol, T.any(Numeric, String, Symbol)]],
        ).void
      }
      def add_stable_stanzas_after(after_name, new_stanzas)
        add_stanzas_after(after_name, new_stanzas, parent: stanza(:stable, type: :block_call))
      end

      private

      sig { returns(T::Hash[Symbol, T.nilable(SendNode)]) }
      def stable_declarations
        nodes = children.dup
        declarations = []
        independent_scopes = [:resource, :head, :patch, :livecheck, :bottle, :service, :test, :fails_with]
        while (node = nodes.pop)
          next if node.type?(:class, :module, :def, :defs)
          next if node.is_a?(BlockNode) && !node.send_node.receiver && independent_scopes.include?(node.method_name)

          if node.is_a?(SendNode) && [:url, :version].include?(node.method_name) && node.arguments.present?
            declarations << node
          end
          nodes.concat(node.child_nodes)
        end

        single_stable_declarations(declarations)
      end

      sig { params(declarations: T::Array[SendNode]).returns(T::Hash[Symbol, T.nilable(SendNode)]) }
      def single_stable_declarations(declarations)
        declarations.group_by(&:method_name).transform_values do |calls|
          call = calls.fetch(0)
          next if !calls.one? || call.receiver
          next unless call.each_ancestor.all? do |scope|
            scope.class_type? || scope.begin_type? ||
            (scope.is_a?(BlockNode) && scope.method?(:stable) && scope.send_node.receiver.nil?)
          end

          call
        end
      end

      sig { params(name: Symbol).returns(Node) }
      def stable_stanza(name)
        stanza_node = matching_stanzas(stable_children, name).first
        raise "Could not find '#{name}' stanza!" if stanza_node.blank?

        stanza_node
      end

      sig { returns(T::Array[Node]) }
      def stable_children
        if (stable_node = stanza(:stable, type: :block_call))
          body_children(T.cast(stable_node, BlockNode).body)
        else
          children
        end
      end
    end
  end
end
