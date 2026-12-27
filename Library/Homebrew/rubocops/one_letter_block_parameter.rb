# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Use `it` instead of a one-letter parameter in single-line blocks.
      #
      # `Style/ItBlockParameter` can only require `it` for every single parameter,
      # including those with descriptive names or in multi-line blocks.
      #
      # @example
      #   # bad
      #   artifacts.map { |a| a.target }
      #
      #   # good
      #   artifacts.map { it.target }
      #   artifacts.map { |artifact| artifact.target }
      class OneLetterBlockParameter < Style::ItBlockParameter
        ONE_LETTER_PARAMETER = /\A\|?\(?[a-z]\)?\|?\z/

        sig { params(node: RuboCop::AST::BlockNode).void }
        def on_block(node)
          super if node.single_line? && node.arguments.source&.match?(ONE_LETTER_PARAMETER)
        end

        # `Style/ItBlockParameter` checks blocks without a named parameter.
        sig { params(node: RuboCop::AST::BlockNode).void }
        def on_itblock(node); end

        sig { params(node: RuboCop::AST::BlockNode).void }
        def on_numblock(node); end

        sig { returns(Symbol) }
        def style = :always
      end
    end
  end
end
