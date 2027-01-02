# typed: strict
# frozen_string_literal: true

require "rubocops/shared/install_steps_helper"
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
          tap_path = processed_source.file_path[%r{(?:\A|.*/)(Taps/[\w.-]+/homebrew-[\w.-]+/)}i, 1]
          unofficial_tap = tap_path && !tap_path.match?(InstallStepsHelper::OFFICIAL_HOMEBREW_TAP_PATH_REGEX)
          cask_block.cask_node.each_descendant(:call) do |node|
            next unless node.is_a?(RuboCop::AST::SendNode)
            next unless node.method?(:no_autobump!)
            next if node.receiver&.self_type? == false

            reasons = reason(node).to_a
            if unofficial_tap
              add_offense(node, message: "`no_autobump!` can only be used in official Homebrew taps.")
            elsif reasons.empty?
              add_offense(node, message: 'Add a reason for exclusion from autobump: `no_autobump! because: "..."`')
            end

            reasons.each { |reason_node| audit_no_autobump(:cask, reason_node) }
          end
        end

        def_node_search :reason, <<~EOS
          (pair (sym :because) ${str sym})
        EOS
      end
    end
  end
end
