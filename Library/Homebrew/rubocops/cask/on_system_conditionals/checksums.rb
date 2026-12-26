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

          macos_blocks = toplevel_os_blocks(:on_macos)
          linux_blocks = toplevel_os_blocks(:on_linux)
          return if macos_blocks.count != 1 || linux_blocks.count != 1

          macos_block = macos_blocks.fetch(0)
          linux_block = linux_blocks.fetch(0)

          macos_sha256_nodes = direct_send_nodes(macos_block).select { |node| node.method?(:sha256) }
          linux_sha256_nodes = direct_send_nodes(linux_block).select { |node| node.method?(:sha256) }
          return if macos_sha256_nodes.count != 1 || linux_sha256_nodes.count != 1

          macos_sha256 = macos_sha256_nodes.fetch(0)
          linux_sha256 = linux_sha256_nodes.fetch(0)

          version_node = toplevel_stanzas.find { |stanza| stanza.stanza_name == :version }&.stanza_node
          return unless version_node.is_a?(RuboCop::AST::SendNode)

          offending_node(linux_block)
          stanza_sequences = [
            toplevel_stanzas,
            RuboCop::Cask::AST::StanzaBlock.new(macos_block, processed_source.comments).stanzas,
            RuboCop::Cask::AST::StanzaBlock.new(linux_block, processed_source.comments).stanzas,
          ]
          stanzas_need_reordering = stanza_sequences.any? do |stanzas|
            stanzas.each_cons(2).any? do |previous, current|
              previous_index = previous&.stanza_index
              current_index = current&.stanza_index
              previous_index && current_index && previous_index > current_index
            end
          end
          stanza_grouping_will_edit = [[macos_block, macos_sha256], [linux_block, linux_sha256]].any? do |block, node|
            stanzas, stanza_index = stanzas_and_index(block, node)
            next false unless stanza_index

            stanza = stanzas.fetch(stanza_index)
            next_stanza = stanzas[stanza_index + 1]
            next false unless next_stanza

            stanza.same_group?(next_stanza) == processed_source[stanza.source_range.last_line].empty?
          end
          comments_would_be_lost = sha256_comments?(macos_block, macos_sha256) ||
                                   sha256_comments?(linux_block, linux_sha256)
          if stanzas_need_reordering || stanza_grouping_will_edit || comments_would_be_lost
            problem OS_SHA256_MESSAGE
            return
          end

          macos_argument = macos_sha256.first_argument
          linux_argument = linux_sha256.first_argument
          identical_sha256_source = if macos_argument && linux_argument &&
                                       macos_argument.source == linux_argument.source &&
                                       (macos_argument.str_type? ||
                                         (macos_argument.sym_type? && macos_argument.value == :no_check))
            macos_argument.source
          end

          replacement = if identical_sha256_source
            "sha256 #{identical_sha256_source}"
          else
            macos_pairs = sha256_pairs(macos_sha256, macos_block, :macos)
            linux_pairs = sha256_pairs(linux_sha256, linux_block, :linux)
            if macos_pairs.nil? || linux_pairs.nil?
              problem OS_SHA256_MESSAGE
              return
            end

            pairs = (macos_pairs + linux_pairs).sort_by do |key, _value|
              RuboCop::Cask::Constants::SHA256_ARCH_ORDER.index(key) || raise("unexpected sha256 key: #{key}")
            end
            width = pairs.map { |key, _value| key.length }.max.to_i
            prefix = "sha256 "
            continuation = " " * (version_node.source_range.column + prefix.length)
            pairs.each_with_index.map do |(key, value), index|
              key_with_padding = "#{key}:".ljust(width + 2)
              line_prefix = index.zero? ? prefix : continuation
              "#{line_prefix}#{key_with_padding}#{value}"
            end.join(",\n")
          end

          problem OS_SHA256_MESSAGE do |corrector|
            indentation = " " * version_node.source_range.column
            corrector.insert_after(range_by_whole_lines(version_node.source_range, include_final_newline: false),
                                   "\n#{indentation}#{replacement}")
            os_blocks_and_sha256 = [[macos_block, macos_sha256], [linux_block, linux_sha256]]
            remove_both_os_blocks = os_blocks_and_sha256.all? { |block, node| block.block_body == node }
            os_blocks_and_sha256.each_with_index do |(block, node), index|
              removal_node = node
              removal_node = block if block.block_body == node
              range = range_by_whole_lines(removal_node.source_range, include_final_newline: true)
              if remove_both_os_blocks && index.zero? &&
                 (preceding_blank_line = processed_source.buffer.source[...range.begin_pos].to_s[/\n[ \t]*\n\z/])
                range = range.adjust(begin_pos: -(preceding_blank_line.length - 1))
              end
              stanzas, stanza_index = stanzas_and_index(block, node)
              preserve_following_blank_line = if stanza_index&.positive?
                previous_stanza = stanzas.fetch(stanza_index - 1)
                next_stanza = stanzas[stanza_index + 1]
                next_stanza && !previous_stanza.same_group?(next_stanza)
              end
              following_blank_line = ""
              unless preserve_following_blank_line
                following_blank_line = processed_source.buffer.source[range.end_pos..].to_s[/\A[ \t]*\n/].to_s
              end
              corrector.remove(range.adjust(end_pos: following_blank_line.length))
            end
          end
        end
      end
    end
  end
end
