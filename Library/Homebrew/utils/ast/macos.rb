# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class CaskAST
      sig { returns(T::Boolean) }
      def depends_on_macos?
        stanzas(:depends_on).any? do |stanza_node|
          stanza_node.arguments.any? do |argument|
            literal_value(argument) == :macos ||
              (argument.hash_type? && T.cast(argument, RuboCop::AST::HashNode).pairs.any? do |pair|
                literal_value(pair.key) == :macos
              end)
          end
        end
      end

      # The value of the top-level `depends_on macos:` stanza.
      sig { returns(T.nilable(Node)) }
      def depends_on_macos_value
        top_level_stanzas(:depends_on).flat_map { |stanza| stanza.arguments.grep(RuboCop::AST::HashNode) }
                                      .flat_map(&:pairs)
                                      .find { |pair| literal_value(pair.key) == :macos }
                                      &.value
      end

      # Sets the minimum macOS version of the `depends_on macos:` stanza, adding
      # the stanza when it is missing. Returns `false` when the minimum version
      # cannot be expressed, e.g. an exact version list or a maximum.
      sig { params(version: Symbol).returns(T::Boolean) }
      def update_depends_on_macos_minimum!(version)
        if (macos_value = depends_on_macos_value)
          return false unless minimum_macos_value?(macos_value)

          tree_rewriter.replace(macos_value.source_range, ruby_literal(version))
          return true
        end

        # A second stanza alongside a bare `depends_on :macos` would be flagged
        # as redundant by `Homebrew/OSDependsOn`.
        bare_stanza_node = top_level_stanzas(:depends_on).find do |node|
          argument = node.first_argument
          argument&.sym_type? && literal_value(argument) == :macos
        end
        if (bare_argument = bare_stanza_node&.first_argument)
          tree_rewriter.replace(bare_argument.source_range, "macos: #{ruby_literal(version)}")
          return true
        end

        return false if depends_on_macos?

        new_stanza = "depends_on macos: #{ruby_literal(version)}"

        if (existing_stanza = top_level_stanzas(:depends_on).last)
          line_range = whole_line_range(existing_stanza.source_range)
          indent = " " * existing_stanza.source_range.column
          new_line = "#{indent}#{new_stanza}\n"
          # `Cask/StanzaOrder` sorts `macos:` before `maximum_macos:`.
          if existing_stanza.source.start_with?("depends_on maximum_macos:")
            tree_rewriter.insert_before(line_range, new_line)
          else
            tree_rewriter.insert_after(line_range, new_line)
          end
          return true
        end

        successor = stanza_successor(:depends_on)
        return false if successor.nil?

        indent = " " * successor.source_range.column
        line_range = whole_line_range(successor.source_range)
        separator = "\n" unless cask_contents[0...line_range.begin_pos].to_s.match?(/(\n\n|do\n)\z/)
        tree_rewriter.insert_before(line_range, "#{separator}#{indent}#{new_stanza}\n\n")
        true
      end

      private

      # Only a bare symbol or a `>=` comparison states a minimum macOS version.
      sig { params(node: Node).returns(T::Boolean) }
      def minimum_macos_value?(node)
        return true if node.sym_type?
        return false unless node.str_type?

        node.str_content&.match?(/\A\s*>=/) || false
      end

      # The first top-level stanza which must be ordered after `name`.
      sig { params(name: Symbol).returns(T.nilable(SendNode)) }
      def stanza_successor(name)
        stanza_order = RuboCop::Cask::Constants::STANZA_ORDER
        index = stanza_order.index(name)
        return if index.nil?

        body_children(cask_block.body).grep(SendNode).find do |node|
          successor_index = stanza_order.index(node.method_name)
          successor_index.present? && successor_index > index
        end
      end

      sig { params(range: Parser::Source::Range).returns(Parser::Source::Range) }
      def whole_line_range(range)
        range.with(
          begin_pos: range.begin_pos - range.column,
          end_pos:   line_end_pos(range.end_pos),
        )
      end

      sig { params(position: Integer).returns(Integer) }
      def line_end_pos(position)
        newline_pos = cask_contents.index("\n", position)
        newline_pos&.succ || cask_contents.length
      end
    end
  end
end
