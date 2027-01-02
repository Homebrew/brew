# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      private

      sig { params(stanza_node: Node, value: T.any(Numeric, String, Symbol)).void }
      def replace_stanza_value(stanza_node, value)
        stanza_node = T.cast(stanza_node, T.any(SendNode, BlockNode))
        argument = stanza_node.first_argument
        raise "Could not find '#{stanza_node.method_name}' stanza value!" if argument.blank?

        tree_rewriter.replace(argument.source_range, ruby_literal(value))
      end

      sig { params(stanza_node: Node, key: Symbol, value: T.any(Numeric, String, Symbol)).void }
      def replace_stanza_hash_value(stanza_node, key, value)
        stanza_node = T.cast(stanza_node, T.any(SendNode, BlockNode))
        pair = stanza_node.arguments.grep(RuboCop::AST::HashNode).flat_map(&:pairs).find do |hash_pair|
          literal_value(hash_pair.key) == key
        end
        raise "Could not find '#{key}' value in '#{stanza_node.method_name}' stanza!" if pair.blank?

        tree_rewriter.replace(pair.value.source_range, ruby_literal(value))
      end

      sig { params(stanza_node: Node, remove_leading_comments: T::Boolean).returns(Parser::Source::Range) }
      def stanza_removal_range(stanza_node, remove_leading_comments:)
        stanza_range = T.let(node_range(stanza_node), Parser::Source::Range)
        if remove_leading_comments
          processed_source.comments.reverse_each do |comment|
            comment_range = node_range(comment)
            next if comment_range.last_line != stanza_range.first_line - 1
            next if comment_range.column != stanza_range.column

            stanza_range = stanza_range.with(begin_pos: comment_range.begin_pos)
          end
        end

        # stanza is probably followed by a newline character
        # try to delete it if so
        trailing_range = stanza_range.with(begin_pos: stanza_range.end_pos,
                                           end_pos:   stanza_range.end_pos + 1)
        if trailing_range.source.chomp.empty?
          stanza_range = stanza_range.adjust(end_pos: 1)

          # stanza_node is probably indented
          # since a trailing newline has been removed,
          # try to delete leading whitespace on line
          leading_range = stanza_range.with(begin_pos: stanza_range.begin_pos - stanza_range.column,
                                            end_pos:   stanza_range.begin_pos)
          if leading_range.source.strip.empty?
            stanza_range = stanza_range.adjust(begin_pos: -stanza_range.column)

            # if the stanza was preceded by a blank line, it should be removed
            # that is, if the two previous characters are newlines,
            # then delete one of them
            leading_range = stanza_range.with(begin_pos: stanza_range.begin_pos - 2,
                                              end_pos:   stanza_range.begin_pos)
            stanza_range = stanza_range.adjust(begin_pos: -1) if leading_range.source.chomp.chomp.empty?
          end
        end

        stanza_range
      end

      sig {
        params(
          range:                         Parser::Source::Range,
          include_following_blank_lines: T::Boolean,
        ).returns(Parser::Source::Range)
      }
      def whole_line_range(range, include_following_blank_lines: false)
        begin_pos = range.begin_pos - range.column
        end_pos = line_end_pos(range.end_pos)
        if include_following_blank_lines
          while end_pos < formula_contents.length
            next_line_end = line_end_pos(end_pos)
            break unless formula_contents[end_pos...next_line_end].to_s.strip.empty?

            end_pos = next_line_end
          end
        end
        range.with(begin_pos:, end_pos:)
      end

      sig { params(position: Integer).returns(Integer) }
      def line_end_pos(position)
        newline_pos = formula_contents.index("\n", position)
        newline_pos&.succ || formula_contents.length
      end
    end
  end
end
