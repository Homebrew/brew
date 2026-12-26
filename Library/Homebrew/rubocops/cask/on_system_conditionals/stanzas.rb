# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      class OnSystemConditionals
        private

        sig {
          params(block: RuboCop::AST::BlockNode, node: RuboCop::AST::SendNode)
            .returns([T::Array[RuboCop::Cask::AST::Stanza], T.nilable(Integer)])
        }
        def stanzas_and_index(block, node)
          stanzas = inner_stanzas(block, processed_source.comments)
          stanza_index = stanzas.index { |stanza| stanza.stanza_node == node }
          [stanzas, stanza_index]
        end

        sig { params(nodes: RuboCop::AST::Node).returns(T::Boolean) }
        def comments_in_node_ranges?(*nodes)
          processed_source.comments.any? do |comment|
            comment_range = comment.source_range

            nodes.any? do |node|
              node_range = node.source_range
              node_range.begin_pos <= comment_range.begin_pos && comment_range.end_pos <= node_range.end_pos
            end
          end
        end

        sig { params(method: Symbol).returns(T::Array[RuboCop::AST::BlockNode]) }
        def toplevel_os_blocks(method)
          toplevel_stanzas.filter_map do |stanza|
            node = stanza.stanza_node
            node if stanza.stanza_name == method && node.is_a?(RuboCop::AST::BlockNode)
          end
        end

        sig { params(block: RuboCop::AST::BlockNode).returns(T::Array[RuboCop::AST::SendNode]) }
        def direct_send_nodes(block)
          body = block.block_body
          return [] unless body

          (body.begin_type? ? body.child_nodes : [body]).select do |node|
            node.is_a?(RuboCop::AST::SendNode) && node.receiver.nil?
          end
        end

        sig {
          params(
            sha256_node: RuboCop::AST::SendNode,
            block:       RuboCop::AST::BlockNode,
            os:          Symbol,
          ).returns(T.nilable(T::Array[[Symbol, String]]))
        }
        def sha256_pairs(sha256_node, block, os)
          argument = sha256_node.first_argument
          return unless argument

          if argument.hash_type?
            allowed_keys = SHA256_KEYS.fetch(os).values.uniq
            allowed_keys << :x86_64 if os == :macos
            return if argument.pairs.any? do |pair|
              !pair.key.sym_type? || !pair.value.str_type? || !allowed_keys.include?(pair.key.value)
            end

            return argument.pairs.map { |pair| [pair.key.value, pair.value.source] }
          end
          return unless argument.str_type?

          toplevel_depends_on_nodes = toplevel_stanzas.filter_map do |stanza|
            node = stanza.stanza_node
            node if stanza.stanza_name == :depends_on && node.is_a?(RuboCop::AST::SendNode)
          end
          arch_values = (toplevel_depends_on_nodes + direct_send_nodes(block)).filter_map do |node|
            next unless node.method?(:depends_on)

            node.arguments.filter_map do |node_argument|
              next unless node_argument.hash_type?

              pair = node_argument.pairs.find { |candidate| candidate.key.sym_type? && candidate.key.value == :arch }
              next unless pair

              if pair.value.sym_type?
                pair.value.value
              elsif pair.value.array_type? && pair.value.values.all?(&:sym_type?)
                pair.value.values.map(&:value)
              else
                false
              end
            end
          end.flatten
          return if arch_values.any? { |value| !value.is_a?(Symbol) }

          keys = if arch_values.empty?
            SHA256_KEYS.fetch(os).values.uniq
          else
            symbol_arch_values = arch_values.grep(Symbol)
            return if symbol_arch_values.any? { |arch| !SHA256_KEYS.fetch(os).key?(arch) }

            symbol_arch_values.filter_map { |arch| SHA256_KEYS.fetch(os)[arch] }.uniq
          end
          keys.map { |key| [key, argument.source] }
        end

        sig { params(block: RuboCop::AST::BlockNode, node: RuboCop::AST::SendNode).returns(T::Boolean) }
        def sha256_comments?(block, node)
          attached = processed_source.comments.any? do |comment|
            comment_range = comment.source_range
            comment_range.line.between?(node.first_line, node.last_line) ||
              comment_range.last_line == node.first_line - 1
          end
          return true if attached
          return false if block.block_body != node
          return true if comments_in_node_ranges?(block)

          processed_source.comments.any? do |comment|
            comment_range = comment.source_range
            comment_range.line == block.last_line || comment_range.last_line == block.first_line - 1
          end
        end
      end
    end
  end
end
