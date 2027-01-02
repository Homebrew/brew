# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      class OnSystemConditionals
        private

        sig { void }
        def simplify_os_sha256_stanzas
          return if toplevel_stanzas.any? { |stanza| stanza.stanza_name == :sha256 }

          macos = os_sha256_stanza(:on_macos)
          linux = os_sha256_stanza(:on_linux)
          return if !macos || !linux

          macos_block, macos_sha256 = macos
          linux_block, linux_sha256 = linux
          version_node = toplevel_stanzas.find { |stanza| stanza.stanza_name == :version }&.stanza_node
          return unless version_node.is_a?(RuboCop::AST::SendNode)

          offending_node(linux_block)
          os_blocks_and_sha256 = [macos, linux]
          if conflicting_stanza_edits?(os_blocks_and_sha256)
            problem OS_SHA256_MESSAGE
            return
          end

          identical_sha256_source = shared_checksum_source(macos_sha256, linux_sha256)

          replacement = if identical_sha256_source
            "sha256 #{identical_sha256_source}"
          else
            macos_pairs = sha256_pairs(macos_sha256, macos_block, :macos)
            linux_pairs = sha256_pairs(linux_sha256, linux_block, :linux)
            if macos_pairs.nil? || linux_pairs.nil?
              problem OS_SHA256_MESSAGE
              return
            end

            format_sha256_pairs(macos_pairs + linux_pairs, node_range(version_node).column)
          end

          replace_os_checksums(version_node, os_blocks_and_sha256, replacement)
        end

        sig {
          params(version_node:         RuboCop::AST::SendNode,
                 os_blocks_and_sha256: T::Array[[RuboCop::AST::BlockNode, RuboCop::AST::SendNode]],
                 replacement:          String)
            .void
        }
        def replace_os_checksums(version_node, os_blocks_and_sha256, replacement)
          problem OS_SHA256_MESSAGE do |corrector|
            indentation = " " * node_range(version_node).column
            corrector.insert_after(range_by_whole_lines(version_node.source_range, include_final_newline: false),
                                   "\n#{indentation}#{replacement}")
            remove_both_os_blocks = os_blocks_and_sha256.all? { |block, node| block.block_body == node }
            os_blocks_and_sha256.each_with_index do |(block, node), index|
              removal_node = node
              removal_node = block if block.block_body == node
              range = range_by_whole_lines(removal_node.source_range, include_final_newline: true)
              range = include_preceding_blank_line(range) if remove_both_os_blocks && index.zero?
              following_blank_line = ""
              unless preserve_following_blank_line?(block, node)
                following_blank_line = processed_source.buffer.source[range.end_pos..].to_s[/\A[ \t]*\n/].to_s
              end
              corrector.remove(range.adjust(end_pos: following_blank_line.length))
            end
          end
        end

        sig { params(range: Parser::Source::Range).returns(Parser::Source::Range) }
        def include_preceding_blank_line(range)
          blank_line = processed_source.buffer.source[...range.begin_pos].to_s[/\n[ \t]*\n\z/]
          return range unless blank_line

          range.adjust(begin_pos: -(blank_line.length - 1))
        end

        sig { params(block: RuboCop::AST::BlockNode, node: RuboCop::AST::SendNode).returns(T::Boolean) }
        def preserve_following_blank_line?(block, node)
          stanzas, stanza_index = stanzas_and_index(block, node)
          return false unless stanza_index&.positive?

          previous_stanza = stanzas.fetch(stanza_index - 1)
          next_stanza = stanzas[stanza_index + 1]
          !next_stanza.nil? && !previous_stanza.same_group?(next_stanza)
        end

        sig {
          params(macos_sha256: RuboCop::AST::SendNode, linux_sha256: RuboCop::AST::SendNode)
            .returns(T.nilable(String))
        }
        def shared_checksum_source(macos_sha256, linux_sha256)
          macos_argument = macos_sha256.first_argument
          linux_argument = linux_sha256.first_argument
          return if !macos_argument || !linux_argument || macos_argument.source != linux_argument.source

          macos_argument.source if macos_argument.str_type? || node_equals?(macos_argument, :no_check)
        end

        sig { params(os: Symbol).returns(T.nilable([RuboCop::AST::BlockNode, RuboCop::AST::SendNode])) }
        def os_sha256_stanza(os)
          blocks = toplevel_os_blocks(os)
          return unless blocks.one?

          block = blocks.fetch(0)
          nodes = direct_send_nodes(block).select { |node| node.method?(:sha256) }
          [block, nodes.fetch(0)] if nodes.one?
        end

        sig { params(pairs: T::Array[[Symbol, String]], column: Integer).returns(String) }
        def format_sha256_pairs(pairs, column)
          pairs.sort_by! do |key, _value|
            RuboCop::Cask::Constants::SHA256_ARCH_ORDER.index(key) || raise("unexpected sha256 key: #{key}")
          end
          width = pairs.map { |key, _value| key.length }.max.to_i
          prefix = "sha256 "
          continuation = " " * (column + prefix.length)
          pairs.each_with_index.map do |(key, value), index|
            key_with_padding = "#{key}:".ljust(width + 2)
            line_prefix = index.zero? ? prefix : continuation
            "#{line_prefix}#{key_with_padding}#{value}"
          end.join(",\n")
        end

        sig { params(os_blocks_and_sha256: T::Array[[RuboCop::AST::BlockNode, RuboCop::AST::SendNode]]).returns(T::Boolean) }
        def conflicting_stanza_edits?(os_blocks_and_sha256)
          stanza_sequences = [
            toplevel_stanzas,
            *os_blocks_and_sha256.map do |block, _|
              RuboCop::Cask::AST::StanzaBlock.new(block, processed_source.comments).stanzas
            end,
          ]
          return true if stanza_sequences.any? do |stanzas|
            stanzas.each_cons(2).any? do |previous, current|
              previous_index = previous&.stanza_index
              current_index = current&.stanza_index
              previous_index && current_index && previous_index > current_index
            end
          end

          os_blocks_and_sha256.any? do |block, node|
            next true if sha256_comments?(block, node)

            stanzas, stanza_index = stanzas_and_index(block, node)
            next false unless stanza_index

            stanza = stanzas.fetch(stanza_index)
            next_stanza = stanzas[stanza_index + 1]
            next false unless next_stanza

            stanza.same_group?(next_stanza) == processed_source[stanza.source_range.last_line].empty?
          end
        end
      end
    end
  end
end
