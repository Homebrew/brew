# typed: strict
# frozen_string_literal: true

require "rubocops/shared/no_autobump_helper"

module RuboCop
  module Cop
    module Cask
      # Checks where `no_autobump!` is used and its reason.
      # See the {NoAutobumpHelper} module for details of the checks.
      class NoAutobump < Base
        extend AutoCorrector
        include CaskHelp
        include NoAutobumpHelper

        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          owner = cask_tap(:owner)
          find_every_method_call_by_name(cask_block.cask_node, :no_autobump!).each do |node|
            next if node.receiver && !node.receiver.self_type?

            reasons = reason(node).to_a
            if reasons.empty?
              add_offense(node, message: 'Add a reason for exclusion from autobump: `no_autobump! because: "..."`')
            else
              reasons.each { |reason_node| audit_no_autobump(:cask, reason_node) }
            end

            next if owner.nil? || owner.casecmp?("homebrew")

            add_offense(node, message: "`no_autobump!` can only be used in official Homebrew taps.")
          end
        end

        def_node_search :reason, <<~EOS
          (pair (sym :because) ${str sym})
        EOS
      end
    end
  end
end
