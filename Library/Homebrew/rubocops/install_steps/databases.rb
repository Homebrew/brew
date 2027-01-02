# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class InstallSteps
        private

        sig {
          params(
            direct_nodes:      T::Array[RuboCop::AST::Node],
            formula_body:      RuboCop::AST::Node,
            step_nodes:        T::Hash[RuboCop::AST::Node, T::Array[String]],
            removable_methods: T::Array[RuboCop::AST::Node],
          ).void
        }
        def add_postgresql_step_nodes(direct_nodes, formula_body, step_nodes, removable_methods)
          log_node = direct_nodes.find { |node| normalised_install_step_source(node) == '(var/"log").mkpath' }
          datadir_node = direct_nodes.find do |node|
            normalised_install_step_source(node) == "postgresql_datadir.mkpath"
          end
          guard_node = direct_nodes.find do |node|
            normalised_install_step_source(node) == GITHUB_ACTIONS_GUARD_SOURCE
          end
          init_node = direct_nodes.find do |node|
            normalised_install_step_source(node).match?(POSTGRESQL_INIT_SOURCE_REGEX)
          end
          return if log_node.nil? || datadir_node.nil? || guard_node.nil? || init_node.nil?
          return unless nodes_in_source_order?([log_node, datadir_node, guard_node, init_node])

          marker_method = postgresql_marker_method(formula_body)
          return unless marker_method

          match = normalised_install_step_source(init_node).match(POSTGRESQL_INIT_SOURCE_REGEX)
          return if match.nil?

          locale = match[1]
          step_nodes[log_node] = ["mkdir_p \"log\""]
          step_nodes[datadir_node] = []
          step_nodes[guard_node] = []
          init_step_line = "init_data_dir formula_name, using: :postgresql"
          init_step_line += ', locale: "C"' if locale == "C"
          step_nodes[init_node] = [init_step_line]
          pg_version_calls = formula_body.each_descendant(:send).count do |node|
            T.cast(node, RuboCop::AST::SendNode).method?(:pg_version_exists?)
          end
          removable_methods << marker_method if pg_version_calls == 1
        end

        sig { params(formula_body: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
        def postgresql_marker_method(formula_body)
          datadir_method = find_method_def(formula_body, :postgresql_datadir)
          marker_method = find_method_def(formula_body, :pg_version_exists?)
          return if datadir_method.nil? || marker_method.nil?
          return if normalised_install_step_source(datadir_method) != POSTGRESQL_DATADIR_METHOD_SOURCE
          return if normalised_install_step_source(marker_method) != POSTGRESQL_MARKER_METHOD_SOURCE

          marker_method
        end

        sig {
          params(
            direct_nodes: T::Array[RuboCop::AST::Node],
            formula_body: RuboCop::AST::Node,
            step_nodes:   T::Hash[RuboCop::AST::Node, T::Array[String]],
          ).void
        }
        def add_mysql_step_nodes(direct_nodes, formula_body, step_nodes)
          datadir_method = find_method_def(formula_body, :datadir)
          return if datadir_method.nil?
          return if normalised_install_step_source(datadir_method) != MYSQL_DATADIR_METHOD_SOURCE

          add_mysql_data_step_nodes(direct_nodes, step_nodes, MYSQL_INITIALISE_SOURCE, :mysql)
        end

        sig {
          params(
            direct_nodes:      T::Array[RuboCop::AST::Node],
            step_nodes:        T::Hash[RuboCop::AST::Node, T::Array[String]],
            initialise_source: String,
            using:             Symbol,
          ).void
        }
        def add_mysql_data_step_nodes(direct_nodes, step_nodes, initialise_source, using)
          datadir_node = direct_nodes.find { |node| normalised_install_step_source(node) == '(var/"mysql").mkpath' }
          guard_node = direct_nodes.find do |node|
            normalised_install_step_source(node) == GITHUB_ACTIONS_GUARD_SOURCE
          end
          init_node = direct_nodes.find do |node|
            normalised_install_step_source(node) == initialise_source
          end
          return if datadir_node.nil? || guard_node.nil? || init_node.nil?
          return unless nodes_in_source_order?([datadir_node, guard_node, init_node])

          step_nodes[datadir_node] = []
          step_nodes[guard_node] = []
          step_nodes[init_node] = ["init_data_dir \"mysql\", using: :#{using}"]
        end

        sig { params(nodes: T::Array[RuboCop::AST::Node]).returns(T::Boolean) }
        def nodes_in_source_order?(nodes)
          nodes.each_index.all? do |index|
            index.zero? || start_column(nodes.fetch(index - 1)) < start_column(nodes.fetch(index))
          end
        end
      end
    end
  end
end
