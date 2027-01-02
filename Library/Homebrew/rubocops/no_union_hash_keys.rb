# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Flags a `T::Hash` that can have both `String` and `Symbol` keys, or both `String` and `Pathname`
      # keys. These can have the same text without being equal, so `hash["name"]` does not find a value
      # stored as `hash[:name]` and Sorbet cannot report it. Convert the keys to one type where the
      # hash is created instead.
      #
      # Other unions are allowed because their types cannot be mistaken for each other, such as
      # `T.any(Integer, String)`.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # sig { params(cookies: T::Hash[T.any(String, Symbol), String]).void }
      #
      # # good
      # sig { params(cookies: T::Hash[String, String]).void }
      # ```
      class NoUnionHashKeys < Base
        MSG = "Use one type for hash keys. A `String` never equals a `Symbol` or `Pathname` with the same text."
        RESTRICT_ON_SEND = [:[]].freeze

        # Whether a type is the given constant or a union that includes it.
        def_node_matcher :includes_type?, <<~PATTERN
          {
            (const {nil? cbase} %1)
            (send (const {nil? cbase} :T) {:any :nilable} <#includes_type?(%1) ...>)
          }
        PATTERN

        def_node_matcher :union_hash_key, <<~PATTERN
          (send
            (const (const {nil? cbase} :T) :Hash) :[]
            $[send #includes_type?(:String) #includes_type?({:Symbol :Pathname})]
            _)
        PATTERN

        # The `T::Hash` receiver is a constant, so it needs no `&.`.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          union_hash_key(node) { |key_type| add_offense(key_type) }
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend
      end
    end
  end
end
