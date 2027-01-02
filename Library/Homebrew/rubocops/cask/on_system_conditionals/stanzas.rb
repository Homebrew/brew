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
              start_column(node) <= comment_range.begin_pos && comment_range.end_pos <= end_column(node)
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
          body_children(block.block_body).grep(RuboCop::AST::SendNode).select { |node| node.receiver.nil? }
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

          return explicit_sha256_pairs(argument, os) if argument.is_a?(RuboCop::AST::HashNode)
          return unless argument.str_type?

          toplevel_depends_on_nodes = toplevel_stanzas.filter_map do |stanza|
            node = stanza.stanza_node
            node if stanza.stanza_name == :depends_on && node.is_a?(RuboCop::AST::SendNode)
          end
          arch_values = architectures_from_dependencies(block, toplevel_depends_on_nodes)
          return if arch_values.any? { |value| !value.is_a?(Symbol) }

          keys = if arch_values.empty?
            SHA256_KEYS.fetch(os).values.uniq
          else
            symbol_arch_values = arch_values.grep(Symbol)
            return if symbol_arch_values.any? { |arch| !SHA256_KEYS.fetch(os).key?(arch) }

            symbol_arch_values.filter_map { |arch| SHA256_KEYS.fetch(os)[arch] }.uniq
          end
          keys.map { |key| [key, argument.source.to_s] }
        end

        sig {
          params(block: RuboCop::AST::BlockNode, toplevel_depends_on_nodes: T::Array[RuboCop::AST::SendNode])
            .returns(T::Array[T.any(Symbol, String)])
        }
        def architectures_from_dependencies(block, toplevel_depends_on_nodes)
          (toplevel_depends_on_nodes + direct_send_nodes(block)).filter_map do |node|
            next unless node.method?(:depends_on)

            node.arguments.filter_map do |node_argument|
              next unless node_argument.is_a?(RuboCop::AST::HashNode)

              pair = node_argument.pairs.find { |candidate| symbol_key(candidate) == :arch }
              next unless pair

              value = pair.value
              if value.is_a?(RuboCop::AST::SymbolNode)
                value.value
              elsif value.is_a?(RuboCop::AST::ArrayNode) && value.values.all?(&:sym_type?)
                value.values.map(&:value)
              else
                value.source
              end
            end
          end.flatten
        end

        sig { params(argument: RuboCop::AST::HashNode, os: Symbol).returns(T.nilable(T::Array[[Symbol, String]])) }
        def explicit_sha256_pairs(argument, os)
          allowed_keys = SHA256_KEYS.fetch(os).values.uniq
          allowed_keys << :x86_64 if os == :macos
          pairs = argument.pairs.filter_map do |pair|
            key = symbol_key(pair)
            [key, pair.value.source.to_s] if key && pair.value.str_type? && allowed_keys.include?(key)
          end
          return if pairs.length != argument.pairs.length

          pairs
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
