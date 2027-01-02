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

      sig { params(name: Symbol, within: Symbol).returns(T::Boolean) }
      def stanza_anywhere?(name, within:)
        cask_block.each_node(:block).grep(BlockNode).any? do |block_node|
          next false if block_node.method_name != within || block_node.receiver.present?

          block_node.each_node(:send).grep(SendNode).any? do |send_node|
            send_node.method_name == name && send_node.receiver.nil? && send_node.first_argument.present?
          end
        end
      end

      sig { params(name: Symbol, within: T.nilable(Symbol)).returns(T.nilable(T.any(Numeric, String, Symbol))) }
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
