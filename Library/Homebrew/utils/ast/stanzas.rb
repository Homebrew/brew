# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class CaskAST
      sig { params(name: Symbol, value: T.any(Numeric, String, Symbol)).void }
      def replace_first_stanza_value(name, value)
        stanza_node = stanzas(name).first
        raise "Could not find '#{name}' stanza!" if stanza_node.blank?

        replace_stanza_argument(stanza_node, value)
      end

      sig { params(name: Symbol, within: T.nilable(Symbol)).returns(T::Boolean) }
      def stanza?(name, within: nil)
        stanzas(name, within:).present?
      end

      # The literal values of every `name` stanza for the current OS, including those for other architectures.
      sig { params(name: Symbol).returns(T::Array[T.any(Numeric, String, Symbol)]) }
      def stanza_values(name)
        stanzas(name).filter_map do |stanza_node|
          for_current_os = stanza_node.each_ancestor(:block).grep(BlockNode).all? do |block|
            os_name = block.method_name.to_s.delete_prefix("on_").to_sym
            or_condition = literal_value(block.send_node.first_argument)
            if OnSystem::BASE_OS_OPTIONS.include?(os_name) || MacOSVersion::SYMBOLS.key?(os_name)
              OnSystem.os_condition_met?(os_name, or_condition)
            elsif MacOSVersion::RELEASES.key?(os_name)
              # `OnSystem` rejects macOS versions that are older than any Homebrew supports.
              OnSystem.os_condition_met?(:macos) && or_condition == :or_newer
            else
              true
            end
          end
          literal_value(stanza_node.first_argument) if for_current_os
        end
      end

      # Remove every stanza with one of the `names`, the `on_*` blocks that only contain them
      # and the blank line after each.
      sig { params(names: Symbol).void }
      def remove_stanzas(*names)
        stanza_nodes = names.flat_map { |name| stanzas(name) }
        blocks = cask_block.each_descendant(:block).grep(BlockNode).select do |block|
          children = body_children(block.body)
          children.any? && (children - stanza_nodes).empty?
        end
        [*stanza_nodes, *blocks].each do |node|
          range = whole_line_range(node_range(node))
          range = range.adjust(end_pos: 1) if cask_contents[range.end_pos] == "\n"
          tree_rewriter.remove(range)
        end
      end

      sig { params(name: Symbol, within: Symbol).returns(T::Boolean) }
      def stanza_anywhere?(name, within:)
        cask_block.each_node(:block).grep(BlockNode).any? do |block_node|
          next false if block_node.method_name != within || block_node.receiver.present?

          block_node.each_node(:send).grep(SendNode).any? do |send_node|
            send_node.method_name == name && send_node.receiver.nil? && send_node.first_argument.present?
          end
        end
      end

      sig { params(name: Symbol, within: T.nilable(Symbol)).returns(T.untyped) }
      def first_stanza_value(name, within: nil)
        stanza_node = stanzas(name, within:).first
        return if stanza_node.blank?

        literal_value(stanza_node.first_argument)
      end

      sig {
        params(
          name:      Symbol,
          old_value: T.any(Numeric, String, Symbol),
          new_value: T.any(Numeric, String, Symbol),
          within:    T.nilable(Symbol),
        ).returns(Integer)
      }
      def replace_stanza_value(name, old_value, new_value, within: nil)
        replacement_count = T.let(0, Integer)
        stanzas(name, within:).each do |stanza_node|
          if literal_value(stanza_node.first_argument) == old_value
            replace_stanza_argument(stanza_node, new_value)
            replacement_count += 1
          end

          stanza_node.arguments.grep(RuboCop::AST::HashNode).each do |hash_node|
            hash_node.pairs.each do |pair|
              next if literal_value(pair.value) != old_value

              tree_rewriter.replace(pair.value.source_range, ruby_literal(new_value))
              replacement_count += 1
            end
          end
        end

        replacement_count
      end

      sig { params(name: Symbol, old_value: T.any(Numeric, String, Symbol)).void }
      def replace_root_stanza_with_arch_blocks(name, old_value)
        stanza_node = top_level_stanzas(name).find do |node|
          literal_value(node.first_argument) == old_value
        end
        return if stanza_node.blank?

        indent = " " * node_range(stanza_node).column
        replacement = <<~EOS
          #{indent}on_arm do
          #{indent}  #{name} #{ruby_literal(old_value)}
          #{indent}end
          #{indent}on_intel do
          #{indent}  #{name} #{ruby_literal(old_value)}
          #{indent}end
        EOS
        tree_rewriter.replace(whole_line_range(node_range(stanza_node)), replacement)
      end

      private

      sig { params(name: Symbol, within: T.nilable(Symbol)).returns(T::Array[SendNode]) }
      def stanzas(name, within: nil)
        if within == :root
          nodes = body_children(cask_block.body).grep(SendNode)
        elsif within
          blocks = body_children(cask_block.body).grep(BlockNode).select do |node|
            node.method_name == within && node.receiver.nil?
          end

          nodes = blocks.flat_map { |block| body_children(block.body).grep(SendNode) }
        else
          nodes = cask_block.each_node(:send).grep(SendNode)
        end

        nodes.select do |node|
          node.method_name == name && node.receiver.nil? && node.first_argument.present?
        end
      end

      sig { params(name: Symbol).returns(T::Array[SendNode]) }
      def top_level_stanzas(name)
        body_children(cask_block.body).grep(SendNode).select do |node|
          node.method_name == name && node.receiver.nil? && node.first_argument.present?
        end
      end

      sig { params(stanza_node: SendNode, value: T.any(Numeric, String, Symbol)).void }
      def replace_stanza_argument(stanza_node, value)
        argument = stanza_node.first_argument
        raise "Could not find '#{stanza_node.method_name}' stanza value!" if argument.blank?

        tree_rewriter.replace(argument.source_range, ruby_literal(value))
      end
    end
  end
end
