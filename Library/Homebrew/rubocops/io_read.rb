# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Restricts usage of `IO.read` functions for security reasons.
      class IORead < Base
        MSG = "The use of `IO.%<method>s` is a security risk."

        RESTRICT_ON_SEND = [:read, :readlines].freeze

        # The `IO` receiver is a constant, so it needs no `&.`.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          return if node.receiver != s(:const, nil, :IO)

          argument = node.first_argument
          return if argument.nil? || safe?(argument)

          add_offense(node, message: format(MSG, method: node.method_name))
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def safe?(node)
          if (content = node.str_content)
            !(content.empty? || content.start_with?("|"))
          elsif node.dstr_type? || (node.send_type? && T.cast(node, RuboCop::AST::SendNode).method?(:+))
            safe?(node.children.first)
          else
            false
          end
        end
      end
    end
  end
end
