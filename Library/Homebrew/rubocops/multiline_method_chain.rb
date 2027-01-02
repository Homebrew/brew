# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Keeps one dotted call per line when a method chain is split.
      #
      # @example
      #   # bad
      #   dependents.keys.to_set
      #             .merge(other)
      #
      #   # good
      #   dependents.keys.to_set.merge(other)
      #   dependents.keys
      #             .to_set
      #             .merge(other)
      class MultilineMethodChain < Base
        extend AutoCorrector

        MSG = "Keep one dotted call per line in a multiline chain."

        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          return if node.single_line? || (node.block_node || node).chained?

          dots = T.let([], T::Array[Parser::Source::Range])
          call = T.let(node, T.nilable(RuboCop::AST::Node))
          while call.is_a?(RuboCop::AST::SendNode)
            dots << call.loc.dot if call.dot? || call.safe_navigation?
            call = call.receiver
            call = call.send_node if call.is_a?(RuboCop::AST::BlockNode)
          end
          dots.reverse!
          continuation = dots.find(&:begins_its_line?)
          return unless continuation

          dots.each_cons(2) do |pair|
            dot = pair.fetch(1)
            next unless dot.same_line?(pair.fetch(0))
            # A newline after a heredoc opener would put the call inside the string.
            next if inside_string?(dot)

            add_offense(dot) do |corrector|
              indentation = " " * continuation.column
              corrector.insert_before(dot, "\n#{indentation}")
            end
          end
        end
        alias on_csend on_send

        private

        sig { params(dot: Parser::Source::Range).returns(T::Boolean) }
        def inside_string?(dot)
          ast = processed_source.ast
          return false unless ast

          ast.each_node(:any_str).any? do |str|
            range = str.source_range
            range && str.heredoc? && str.first_line == dot.line && range.begin_pos < dot.begin_pos
          end
        end
      end
    end
  end
end
