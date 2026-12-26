# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    module Cask
      # Checks that the keys of a cask's `arch`/`on_arch_conditional` and
      # `os`/`on_system_conditional` stanza are ordered like the `on_<system>` blocks:
      # ARM before Intel, and macOS before Linux.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # arch intel: "...", arm: "..."
      # arch_var = on_arch_conditional intel: "...", arm: "..."
      # os linux: "...", macos: "..."
      # os_var = on_system_conditional linux: "...", macos: "..."
      #
      # # good
      # arch arm: "...", intel: "..."
      # arch_var = on_arch_conditional arm: "...", intel: "..."
      # os macos: "...", linux: "..."
      # os_var = on_system_conditional macos: "...", linux: "..."
      # ```
      class ConditionalArgumentsOrder < Base
        include HelperFunctions
        extend AutoCorrector

        MESSAGE = "`%<stanza>s` keys should be ordered: %<keys>s"

        ARCH_STANZAS = [:arch, :on_arch_conditional].freeze
        OS_STANZAS = [:os, :on_system_conditional].freeze
        ON_CONDITIONAL_STANZAS = [:on_arch_conditional, :on_system_conditional].freeze

        ARCH_ORDER = [:arm, :intel].freeze
        OS_ORDER = [:macos, :linux].freeze

        # Cask DSL calls have no receiver, so they are never `csend` nodes.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          stanza = node.method_name
          order = case stanza
          when *ARCH_STANZAS then ARCH_ORDER
          when *OS_STANZAS then OS_ORDER
          else return
          end
          return if node.receiver || !(hash = node.first_argument).is_a?(RuboCop::AST::HashNode)

          pairs = hash.pairs
          return unless pairs.all? { |pair| order.include?(symbol_key(pair)) }

          sorted = pairs.each_with_index
                        .sort_by { |pair, index| [order.index(symbol_key(pair)), index] }
                        .map(&:first)
          return if pairs == sorted

          parent = node.parent
          node = parent if parent && conditional_variable?(parent)
          add_offense(node, message: format(MESSAGE, stanza:, keys: order.join(", "))) do |corrector|
            corrector.replace(hash, rebuild(sorted))
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig { params(pairs: T::Array[RuboCop::AST::PairNode]).returns(String) }
        def rebuild(pairs)
          pairs.each.map do |pair|
            "#{pair.key.source}: #{pair.value.source}"
          end.join(", ")
        end

        stanza_names = ON_CONDITIONAL_STANZAS.map(&:inspect).join(" ")
        def_node_matcher :conditional_variable?, <<~PATTERN
          (lvasgn _ (send nil? {#{stanza_names}} ...))
        PATTERN
      end
    end
  end
end
