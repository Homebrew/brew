# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      private

      sig {
        params(
          send_node:    RuboCop::AST::SendNode,
          default_base: Symbol,
        ).returns(T.nilable(String))
      }
      def set_permissions_step_line(send_node, default_base)
        return if send_node.arguments.length != 2

        permissions_node = send_node.arguments.fetch(1)
        return unless permissions_node.str_type?
        return unless (paths = permission_paths_source(send_node.arguments.fetch(0), default_base))

        path_source, base = paths
        base_keyword = if base && base != default_base
          ", base: :#{base}"
        else
          ""
        end
        "set_permissions #{path_source}, #{permissions_node.source}#{base_keyword}"
      end

      sig {
        params(
          send_node:    RuboCop::AST::SendNode,
          default_base: Symbol,
        ).returns(T.nilable(String))
      }
      def set_ownership_step_line(send_node, default_base)
        return unless [1, 2].include?(send_node.arguments.length)
        return unless (paths = permission_paths_source(send_node.arguments.fetch(0), default_base))

        kwargs = T.let([], T::Array[String])
        if send_node.arguments.length == 2
          options = send_node.arguments.fetch(1)
          return unless options.hash_type?

          pairs = T.cast(options, RuboCop::AST::HashNode).pairs
          return if pairs.empty?
          return unless pairs.all? do |pair|
            pair.key.sym_type? && [:user, :group].include?(pair.key.value) && pair.value.str_type?
          end
          return if pairs.map { |pair| pair.key.value }.uniq.length != pairs.length

          kwargs.concat(pairs.map(&:source))
        end

        path_source, base = paths
        kwargs << "base: :#{base}" if base && base != default_base
        "set_ownership #{path_source}#{install_step_kwargs(kwargs)}"
      end

      sig {
        params(
          node:         RuboCop::AST::Node,
          default_base: Symbol,
        ).returns(T.nilable([String, T.nilable(Symbol)]))
      }
      def permission_paths_source(node, default_base)
        path_nodes = node.array_type? ? node.child_nodes : [node]
        return if path_nodes.empty?

        paths = path_nodes.filter_map { |path_node| cask_permission_path(path_node) }
        return if paths.length != path_nodes.length

        absolute_paths, relative_paths = paths.partition { |path| absolute_install_step_path?(path) }
        return if absolute_paths.present? && relative_paths.present?

        base = if relative_paths.present?
          bases = relative_paths.map { |path| path.base || default_base }.uniq
          return if bases.length != 1

          bases.fetch(0)
        end
        source = if node.array_type?
          path_list = paths.map { |path| install_step_path_source(path) }.join(", ")
          "[#{path_list}]"
        else
          install_step_path_source(paths.fetch(0))
        end
        [source, base]
      end

      sig { params(node: RuboCop::AST::Node).returns(T.nilable(InstallStepPath)) }
      def cask_permission_path(node)
        path = install_step_path(node)
        return path if path
        if normalised_install_step_source(node) == "staged_path.to_s"
          return InstallStepPath.new(path: ".", base: :staged_path)
        end
        return unless node.dstr_type?

        dstr_permission_path(T.cast(node, RuboCop::AST::DstrNode))
      end
    end
  end
end
