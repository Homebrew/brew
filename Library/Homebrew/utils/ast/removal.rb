# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      sig { params(name: Symbol, type: T.nilable(Symbol)).void }
      def remove_stanza(name, type: nil)
        stanza_node = stanza(name, type:)
        raise "Could not find '#{name}' stanza!" if stanza_node.blank?

        remove_stanza_node(stanza_node)
      end

      # Selects whole patches or independent platform branches containing only supported declarations.
      # The caller decides whether to remove a branch given all its patch URLs.
      sig {
        params(node: BlockNode, block: T.proc.params(urls: T::Array[String], branch: BlockNode).returns(T::Boolean))
          .returns(T::Array[BlockNode])
      }
      def patches_for_removal(node, &block)
        return [] unless supported_patch_scope?(node)

        children = body_children(node.body)
        calls = scoped_nodes(children)
        unsupported_calls = calls.reject { |call| supported_patch_call?(call) }

        if unsupported_calls.empty?
          urls = patch_urls(calls)
          return [node] if urls.present? && urls.exclude?(nil) && yield(urls.compact.uniq, node)
        end

        return [] if children.any? do |child|
          unsupported_calls.include?(child) || (child.is_a?(SendNode) && child.method_name == :url)
        end

        branches = children.grep(BlockNode)
        return [] unless independent_patch_branches?(branches)

        branches.flat_map { |branch| patches_for_removal(branch, &block) }
      end

      # Patches use stable and platform scopes. Tests can also be declared in Ruby conditionals.
      sig { params(nodes: T::Array[Node], conditionals: T::Boolean).returns(T::Array[Node]) }
      def scoped_nodes(nodes = children, conditionals: false)
        nodes.flat_map do |node|
          nested = if node.is_a?(BlockNode) && node.send_node.receiver.nil? &&
                      [:stable, *OnSystem::BLOCK_NAMES].include?(node.method_name)
            body_children(node.body)
          elsif conditionals && (node.conditional? || node.type?(:when, :in_pattern, :begin, :kwbegin, :and, :or))
            node.child_nodes
          end
          nested ? [node, *scoped_nodes(nested, conditionals:)] : [node]
        end
      end

      # Yields patch blocks in all scopes; the caller returns patches or branches to remove.
      # Removes adjoining comments and platform wrappers emptied by patch removal.
      sig { params(block: T.proc.params(node: BlockNode).returns(T::Array[BlockNode])).void }
      def remove_patches(&block)
        nodes = children.flat_map { |node| node.each_node(:block).to_a }.grep(BlockNode)
        removals = nodes.flat_map do |node|
          next [] if node.method_name != :patch || node.send_node.receiver

          yield(node)
        end

        nodes.reverse_each do |node|
          next if node.send_node.receiver
          next unless OnSystem::BLOCK_NAMES.include?(node.method_name)
          next if node.body.nil?
          next unless body_children(node.body).all? { |child| removals.any? { |removal| removal.equal?(child) } }

          removals.reject! { |removal| node_range(node).contains?(removal.source_range) }
          removals << node
        end
        removals.each { |node| remove_stanza_node(node, remove_leading_comments: true) }
      end

      private

      sig { params(calls: T::Array[RuboCop::AST::Node]).returns(T::Array[T.nilable(String)]) }
      def patch_urls(calls)
        calls.grep(SendNode).select { |call| call.method_name == :url }.map do |call|
          value = call.first_argument
          value.str_content if call.arguments.length == 1 && value&.str_type?
        end
      end

      sig { params(branches: T::Array[BlockNode]).returns(T::Boolean) }
      def independent_patch_branches?(branches)
        return true if branches.length < 2

        # Only split disjoint OS or architecture pairs.
        return false unless branches.all? { |branch| branch.send_node.arguments.empty? }

        [[:on_linux, :on_macos], [:on_arm, :on_intel]].include?(branches.map(&:method_name).sort)
      end

      sig { params(call: Node).returns(T::Boolean) }
      def supported_patch_call?(call)
        case call
        when SendNode
          call.receiver.nil? && [:url, :sha256, :directory, :type, :resolves].include?(call.method_name)
        when BlockNode
          return false unless call.send_node.receiver.nil?
          return false unless call.arguments.empty?

          OnSystem::BLOCK_NAMES.include?(call.method_name)
        else
          false
        end
      end

      sig { params(node: BlockNode).returns(T::Boolean) }
      def supported_patch_scope?(node)
        # Retain stable-only patches to avoid leaving a redundant `stable` block.
        return false unless node.each_ancestor.all? do |parent|
          parent.class_type? || parent.begin_type? ||
          (parent.is_a?(BlockNode) && parent.send_node.receiver.nil? &&
           [:patch, *OnSystem::BLOCK_NAMES].include?(parent.method_name))
        end
        return false unless node.arguments.empty?

        return true if node.method_name != :patch

        arguments = node.send_node.arguments
        return true if arguments.empty?

        strip = literal_value(arguments.first)
        return false if arguments.length != 1 || !strip.is_a?(Symbol)

        strip.to_s.match?(/\Ap\d+\z/)
      end

      sig { params(stanza_node: Node, remove_leading_comments: T::Boolean).void }
      def remove_stanza_node(stanza_node, remove_leading_comments: false)
        tree_rewriter.remove(stanza_removal_range(stanza_node, remove_leading_comments:))
      end
    end
  end
end
