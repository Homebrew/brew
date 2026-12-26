# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class InstallSteps
        private

        sig {
          params(
            node:              T.nilable(RuboCop::AST::Node),
            service_path_dirs: T::Array[InstallStepPath],
            block_name:        Symbol,
          ).void
        }
        def add_redundant_service_path_dirs_offense(node, service_path_dirs, block_name)
          return if node.nil? || service_path_dirs.empty?
          return unless redundant_service_path_dirs_block?(node, service_path_dirs, block_name)

          add_offense(node, message: format(REDUNDANT_SERVICE_PATH_DIRS_MSG, block: block_name)) do |corrector|
            corrector.remove(range_with_surrounding_space(range: node.source_range, side: :left))
          end
        end

        sig {
          params(
            node:              RuboCop::AST::Node,
            service_path_dirs: T::Array[InstallStepPath],
            block_name:        Symbol,
          ).returns(T::Boolean)
        }
        def redundant_service_path_dirs_block?(node, service_path_dirs, block_name)
          body = if node.def_type?
            T.cast(node, RuboCop::AST::DefNode).body
          elsif node.block_type?
            T.cast(node, RuboCop::AST::BlockNode).body
          end
          return false if body.nil?

          direct_nodes = body.begin_type? ? body.child_nodes : [body]
          direct_nodes.all? do |direct_node|
            service_path_dirs.any? do |path_dir|
              redundant_service_path_dir?(direct_node, path_dir, block_name)
            end
          end
        end

        sig {
          params(
            node:       RuboCop::AST::Node,
            path_dir:   InstallStepPath,
            block_name: Symbol,
          ).returns(T::Boolean)
        }
        def redundant_service_path_dir?(node, path_dir, block_name)
          return false unless node.send_type?

          send_node = T.cast(node, RuboCop::AST::SendNode)
          path = if block_name == :post_install && send_node.method?(:mkpath) && send_node.arguments.empty?
            install_step_path(send_node.receiver)
          else
            return false unless [:mkdir, :mkdir_p].include?(send_node.method_name)

            fileutils_receiver = block_name == :post_install &&
                                 send_node.receiver&.const_type? &&
                                 send_node.receiver&.const_name == "FileUtils"
            return false if send_node.receiver.present? && !fileutils_receiver

            install_step_path_with_base(send_node.first_argument, send_node.last_argument, default_base: :var)
          end
          paths_match?(path, path_dir)
        end

        sig { params(block_node: T.nilable(RuboCop::AST::BlockNode)).returns(T::Array[InstallStepPath]) }
        def service_path_dirs(block_node)
          return [] if block_node.nil?

          body = block_node.body
          return [] if body.nil?

          direct_nodes = body.begin_type? ? body.child_nodes : [body]
          paths = direct_nodes.filter_map do |node|
            next unless node.send_type?

            send_node = T.cast(node, RuboCop::AST::SendNode)
            next if send_node.receiver.present? || send_node.arguments.empty?

            path = install_step_path(send_node.first_argument)
            case send_node.method_name
            when :working_dir, :root_dir
              path
            when :input_path, :log_path, :error_log_path
              path_parent(path)
            end
          end
          paths.uniq { |path| path_key(path) }
        end

        sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(Symbol)) }
        def install_step_path_hash_base(node)
          return unless node&.hash_type?

          T.cast(node, RuboCop::AST::HashNode).pairs.each do |pair|
            key = pair.key
            next unless key.sym_type?
            next if T.cast(key, RuboCop::AST::SymbolNode).value != :base

            value = pair.value
            return T.cast(value, RuboCop::AST::SymbolNode).value if value.sym_type?
          end
          nil
        end

        sig { params(path: T.nilable(InstallStepPath)).returns(T.nilable(InstallStepPath)) }
        def path_parent(path)
          return if path.nil?

          parent_path = Pathname.new(path.path).dirname.to_s
          return if parent_path == "."

          InstallStepPath.new(path: parent_path, base: path.base)
        end

        sig { params(path: T.nilable(InstallStepPath), other_path: InstallStepPath).returns(T::Boolean) }
        def paths_match?(path, other_path)
          return false if path.nil?

          path_key(path) == path_key(other_path)
        end

        sig { params(path: InstallStepPath).returns([T.nilable(Symbol), String]) }
        def path_key(path)
          [path.base, path.path]
        end
      end
    end
  end
end
