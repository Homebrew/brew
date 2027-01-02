# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"

module RuboCop
  module Cop
    module FormulaAudit
      # Audits Python formulae that include certain resources
      # to ensure that they also have the correct `uses_from_macos`
      # dependencies.
      class ResourceRequiresDependencies < FormulaCop
        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?

          resource_nodes = find_every_method_call_by_name(body_node, :resource)
          return if resource_nodes.empty?

          uses_from_macos_nodes = find_every_method_call_by_name(body_node, :uses_from_macos)
          depends_on_nodes = find_every_method_call_by_name(body_node, :depends_on)
          uses_from_macos_or_depends_on = declared_dependencies(uses_from_macos_nodes, depends_on_nodes)

          {
            "bcrypt" => %w[pkgconf rust],
            "lxml"   => %w[libxml2 libxslt],
            "pynacl" => ["libsodium"],
            "pyyaml" => ["libyaml"],
          }.each do |resource_name, required_deps|
            found = resource_nodes.find { |node| node.first_argument&.str_content == resource_name }
            next unless found

            kind = "depends_on"
            kind = "uses_from_macos" if resource_name == "lxml" && !depends_on?(:linux)
            next if (required_deps - uses_from_macos_or_depends_on).empty?

            @offensive_node = found
            dependencies = required_deps.map { |req| "`\"#{req}\"`" }.join(" and ")
            problem "Add `#{kind}` lines above for #{dependencies}."
          end
        end

        private

        sig {
          params(uses_from_macos_nodes: T::Array[RuboCop::AST::SendNode],
                 depends_on_nodes:      T::Array[RuboCop::AST::SendNode])
            .returns(T::Array[String])
        }
        def declared_dependencies(uses_from_macos_nodes, depends_on_nodes)
          (uses_from_macos_nodes + depends_on_nodes).filter_map do |node|
            if (dep = node.first_argument).is_a?(RuboCop::AST::HashNode)
              dep_types = dep.values.first
              dep_types = dep_types.array_type? ? dep_types.values : [dep_types]
              dep.keys.first.str_content if dep_types.select(&:sym_type?).map(&:value).include?(:build)
            else
              dep&.str_content
            end
          end
        end
      end
    end
  end
end
