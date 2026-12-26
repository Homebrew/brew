# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    module Cask
      # Checks for empty strings in conditional stanzas.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # arch arm: "-arm64", intel: ""
      # arch_var = on_arch_conditional arm: "", intel: "-x86_64"
      # os macos: "-darwin", linux: ""
      # os_var = on_system_conditional macos: "", linux: "-gnu"
      #
      # # good
      # arch arm: "-arm64"
      # arch_var = on_arch_conditional intel: "-x86_64"
      # os macos: "-darwin"
      # os_var = on_system_conditional linux: "-gnu"
      # ```
      class EmptyConditionalArgument < Base
        include HelperFunctions
        extend AutoCorrector

        MSG_KEY = "Remove the empty `%<key>s:` argument from the `%<stanza>s` stanza."
        MSG_STANZA = "Remove the `%<stanza>s` stanza as all its arguments are empty."

        SYSTEM_STANZAS = [:arch, :os].freeze
        ON_CONDITIONAL_STANZAS = [:on_arch_conditional, :on_system_conditional].freeze
        CONDITIONAL_STANZAS = T.let(
          [*SYSTEM_STANZAS, *ON_CONDITIONAL_STANZAS].freeze,
          T::Array[Symbol],
        )

        # Cask DSL calls have no receiver, so they are never `csend` nodes.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          stanza = node.method_name
          return if !CONDITIONAL_STANZAS.include?(stanza) || node.receiver
          return unless (hash = node.first_argument).is_a?(RuboCop::AST::HashNode)

          pairs = hash.pairs
          return if pairs.none? { |pair| empty_string_value?(pair) }

          if SYSTEM_STANZAS.include?(stanza) && pairs.all? { |pair| empty_string_value?(pair) }
            add_offense(node, message: format(MSG_STANZA, stanza:)) do |corrector|
              corrector.remove(range_by_whole_lines(node.source_range, include_final_newline: true))
            end
            return
          elsif ON_CONDITIONAL_STANZAS.include?(stanza) && pairs.all? { |pair| empty_string_value?(pair) }
            parent = node.parent
            if parent && conditional_variable?(parent)
              add_offense(parent, message: format(MSG_STANZA, stanza:)) do |corrector|
                corrector.remove(range_by_whole_lines(parent.source_range, include_final_newline: true))
              end
            else
              add_offense(node, message: format(MSG_STANZA, stanza:)) do |corrector|
                corrector.replace(node, '""')
              end
            end
            return
          end

          pairs.each_with_index do |pair, index|
            next unless empty_string_value?(pair)

            key = if pair.key.type?(:sym, :str)
              pair.key.children.first
            else
              pair.key.source
            end

            add_offense(pair, message: format(MSG_KEY, stanza:, key:)) do |corrector|
              range = if index.zero?
                node_range(pair).join(node_range(pairs.fetch(1)).begin)
              else
                node_range(pairs.fetch(index - 1)).end.join(node_range(pair).end)
              end
              corrector.remove(range)
            end
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig { params(pair: RuboCop::AST::PairNode).returns(T::Boolean) }
        def empty_string_value?(pair)
          pair.value.str_content == ""
        end

        stanza_names = ON_CONDITIONAL_STANZAS.map(&:inspect).join(" ")
        def_node_matcher :conditional_variable?, <<~PATTERN
          (lvasgn _ (send nil? {#{stanza_names}} ...))
        PATTERN
      end
    end
  end
end
