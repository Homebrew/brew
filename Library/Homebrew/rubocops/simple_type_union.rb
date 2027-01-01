# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Flags a type union that directly contains another union or repeats a type. `T.nilable` is also
      # a union, so it can only be used around `T.any`.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # T.any(String, T.any(Symbol, Integer))
      # T.any(String, T.nilable(Symbol))
      # T.any(String, Symbol, String)
      #
      # # good
      # T.any(String, Symbol, Integer)
      # T.nilable(T.any(String, Symbol))
      # T.any(String, Symbol)
      # ```
      class SimpleTypeUnion < Base
        include IgnoredNode
        extend AutoCorrector

        NESTED_MSG = "Use one `T.any` for a union, inside `T.nilable` if it can be `nil`."
        REPEATED_MSG = "Do not repeat types in a union."
        RESTRICT_ON_SEND = [:any, :nilable].freeze

        def_node_matcher :union?, <<~PATTERN
          (send (const {nil? cbase} :T) {:any :nilable} ...)
        PATTERN

        def_node_matcher :outermost_union?, "[#union? !^#union?]"

        # `T.nilable(T.any(...))` is the only allowed way to combine unions.
        def_node_matcher :nested_union?, <<~PATTERN
          {
            (send _ :any <#union? ...>)
            (send _ :nilable [#union? {(send _ :nilable _) #nested_union?}])
          }
        PATTERN

        def_node_matcher :nilable_union?, <<~PATTERN
          {(send _ :nilable _) (send _ :any <[#union? #nilable_union?] ...>)}
        PATTERN

        # The types passed to `T.any`, including one inside `T.nilable`.
        def_node_matcher :any_types, <<~PATTERN
          {(send _ :any $...) (send _ :nilable [#union? (send _ :any $...)])}
        PATTERN

        # `T` is a constant, so it needs no `&.`.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          return unless outermost_union?(node)

          message = if nested_union?(node)
            NESTED_MSG
          elsif any_types(node)&.uniq!
            REPEATED_MSG
          end
          return unless message

          add_offense(node, message:) do |corrector|
            # Overlapping corrections raise an error, so leave a union inside this one for the next pass.
            next if part_of_ignored_node?(node) || (range = node.source_range).nil?
            next if processed_source.contains_comment?(range)

            receiver = node.receiver&.source
            types = union_types(node).uniq
            union = types.map(&:source).join(", ")
            union = "#{receiver}.any(#{union})" unless types.one?
            union = "#{receiver}.nilable(#{union})" if nilable_union?(node)
            corrector.replace(node, union)
            ignore_node(node)
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig { params(type: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::Node]) }
        def union_types(type)
          return [type] if !type.is_a?(RuboCop::AST::SendNode) || !union?(type)

          type.arguments.flat_map { |argument| union_types(argument) }
        end
      end
    end
  end
end
