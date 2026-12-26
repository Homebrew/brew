# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class InstallSteps
        private

        sig { params(block_node: T.nilable(RuboCop::AST::BlockNode)).void }
        def audit_step_block(block_node)
          return if block_node.nil?

          add_compatibility_step_offenses(block_node)

          if (offense_node = brew_ruby_step_node(block_node))
            offending_node(offense_node)
            problem BREW_RUBY_STEP_MSG
            return
          end

          if (offense_node = install_step_block_offense_node(block_node))
            offending_node(offense_node)
            problem STEP_BLOCK_MSG
            return
          end

          block_node.each_descendant(:send) do |node|
            send_node = T.cast(node, RuboCop::AST::SendNode)
            next if send_node.receiver

            if EXPLICIT_BASE_STEP_METHODS.include?(send_node.method_name)
              add_implicit_var_base_offense(send_node)
            elsif send_node.method?(:run)
              add_implicit_var_run_path_offenses(send_node)
            end
          end
        end

        sig { params(send_node: RuboCop::AST::SendNode).void }
        def add_implicit_var_base_offense(send_node)
          path_node = send_node.first_argument
          return if path_node.nil? || explicit_formula_step_path?(path_node)

          options = send_node.last_argument
          options = nil unless options&.hash_type?
          return if options && T.cast(options, RuboCop::AST::HashNode).pairs.any? do |pair|
            pair.key.sym_type? && pair.key.value == :base
          end

          add_offense(send_node, message: EXPLICIT_BASE_MSG) do |corrector|
            if options
              options = T.cast(options, RuboCop::AST::HashNode)
              pair = options.pairs.last
              if pair
                corrector.insert_after(pair, ", base: :var")
              else
                corrector.replace(options, "base: :var")
              end
            else
              argument = send_node.last_argument
              next if argument.nil?

              corrector.insert_after(argument, ", base: :var")
            end
          end
        end

        sig { params(send_node: RuboCop::AST::SendNode).void }
        def add_implicit_var_run_path_offenses(send_node)
          options = send_node.last_argument
          return unless options&.hash_type?

          T.cast(options, RuboCop::AST::HashNode).pairs.each do |pair|
            next if !pair.key.sym_type? || !RUN_PATH_KEYWORDS.include?(pair.key.value)
            next if explicit_formula_step_path?(pair.value)

            add_offense(pair.value, message: EXPLICIT_BASE_MSG) do |corrector|
              next unless pair.value.str_type?

              path = T.cast(pair.value, RuboCop::AST::StrNode).str_content
              corrector.replace(pair.value, "{{var}}/#{path}".dump)
            end
          end
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def explicit_formula_step_path?(node)
          if node.array_type?
            paths = node.child_nodes
            return paths.present? && paths.all? { |path| explicit_formula_step_path?(path) }
          end
          return false unless node.str_type?

          path = T.cast(node, RuboCop::AST::StrNode).str_content
          return true if path.start_with?("/", "~")

          ABSOLUTE_PATH_TEMPLATE_TOKENS.any? { |token| path.start_with?("{{#{token}}}") }
        end

        sig {
          params(
            node:         T.nilable(RuboCop::AST::Node),
            last_arg:     T.nilable(RuboCop::AST::Node),
            default_base: Symbol,
          ).returns(T.nilable(InstallStepPath))
        }
        def install_step_path_with_base(node, last_arg, default_base:)
          path = install_step_path(node)
          return if path.nil?

          base = install_step_path_hash_base(last_arg)
          return InstallStepPath.new(path: path.path, base:) if base
          if path.base.nil? && !absolute_install_step_path?(path)
            return InstallStepPath.new(path: path.path,
                                       base: default_base)
          end

          path
        end
      end
    end
  end
end
