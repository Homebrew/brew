# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"

module RuboCop
  module Cop
    module FormulaAudit
      # Checks Go build arguments inside staged resources.
      class StdGoArgs < FormulaCop
        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          find_every_method_call_by_name(formula_nodes.body_node, :std_go_args).each do |method|
            next if (receiver = method.receiver) && !receiver.self_type?
            next unless (arguments = method.last_argument).is_a?(RuboCop::AST::HashNode)
            next unless arguments.pairs.any? do |pair|
              node_equals?(pair.key, :ldflags) && node_equals?(pair.value, :goreleaser)
            end
            next unless method.each_ancestor(:block).grep(RuboCop::AST::BlockNode).any? do |block|
              block.method?(:stage) && (stage_receiver = block.receiver) && !stage_receiver.self_type?
            end

            add_offense(method, message: "Do not use `ldflags: :goreleaser` in staged resources; " \
                                         "it uses the formula's metadata.")
          end
        end
      end
    end
  end
end
