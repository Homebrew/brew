# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"
require "rubocops/shared/file_permissions_helper"

module RuboCop
  module Cop
    module FormulaAudit
      # Makes sure that a formula's file permissions are correct.
      # See the {FilePermissionsHelper} module for details of the checks.
      class Files < FormulaCop
        include FilePermissionsHelper

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          audit_file_permissions(formula_nodes.node)
        end
      end
    end
  end
end
