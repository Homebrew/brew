# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      class OSDependsOn
        private

        sig { params(node: RuboCop::AST::SendNode).void }
        def check_redundant_bare_macos(node)
          return unless bare_os_depends_on?(node, :macos)
          return unless sibling_depends_on_calls(node).flat_map { |sibling| depends_on_pairs(sibling) }.any? do |pair|
            MACOS_DEPENDENCY_STANZAS.include?(symbol_key(pair))
          end

          message = "Remove redundant `depends_on :macos`."
          add_offense(node, message:) do |corrector|
            next if processed_source.comments.any? do |comment|
              comment.source_range.line.between?(node.first_line, node.last_line)
            end

            corrector.remove(range_by_whole_lines(node.source_range, include_final_newline: true))
          end
        end

        sig { params(node: RuboCop::AST::SendNode).void }
        def check_conflicting_os_requirements(node)
          return if !bare_os_depends_on?(node, :linux) &&
                    depends_on_pairs(node).none? { |pair| MACOS_DEPENDENCY_STANZAS.include?(symbol_key(pair)) }
          return unless sibling_depends_on_calls(node).any? do |sibling|
            next false if sibling == node

            if bare_os_depends_on?(node, :linux)
              required_os(sibling) == :macos
            else
              bare_os_depends_on?(sibling, :linux)
            end
          end

          add_offense(node, message: "`depends_on` cannot be macOS-only and Linux-only.")
        end

        sig { params(stanza: RuboCop::AST::SendNode, os: Symbol).returns(T::Boolean) }
        def os_only_stanza?(stanza, os)
          if os == :macos
            return MACOS_ONLY_CASK_STANZAS.include?(stanza.method_name) unless stanza.method?(:installer)

            stanza.arguments.any? do |argument|
              argument.hash_type? && argument.pairs.any? { |pair| symbol_key(pair) == :manual }
            end
          else
            LINUX_ONLY_CASK_STANZAS.include?(stanza.method_name)
          end
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::SendNode]) }
        def direct_stanzas(node)
          (node.begin_type? ? node.child_nodes : [node]).filter_map do |child|
            if child.send_type?
              T.cast(child, RuboCop::AST::SendNode)
            elsif child.any_block_type?
              T.cast(child, RuboCop::AST::BlockNode).send_node
            end
          end
        end

        sig { params(stanza: RuboCop::AST::SendNode).returns(T::Array[RuboCop::AST::SendNode]) }
        def platform_block_stanzas(stanza)
          return [] unless PLATFORM_BLOCKS.include?(stanza.method_name)

          block = stanza.parent
          return [] unless block.is_a?(RuboCop::AST::BlockNode)
          return [] unless (body = block.body)

          nested_stanzas = direct_stanzas(body)
          nested_stanzas + nested_stanzas.flat_map { |nested| platform_block_stanzas(nested) }
        end

        sig { params(stanza: RuboCop::AST::SendNode).returns(Parser::Source::Range) }
        def full_stanza_source_range(stanza)
          parent = stanza.parent
          return parent.source_range if parent.is_a?(RuboCop::AST::BlockNode) && parent.send_node == stanza

          stanza.source_range
        end

        sig { params(node: RuboCop::AST::SendNode).returns(T::Array[RuboCop::AST::SendNode]) }
        def sibling_depends_on_calls(node)
          parent = node.parent
          siblings = parent&.begin_type? ? parent.child_nodes : [node]
          siblings.select { |sibling| sibling.send_type? && sibling.method?(:depends_on) }
        end

        sig { params(node: RuboCop::AST::SendNode, os: Symbol).returns(T::Boolean) }
        def bare_os_depends_on?(node, os)
          !!(node.first_argument&.sym_type? && node.first_argument.value == os)
        end
      end
    end
  end
end
