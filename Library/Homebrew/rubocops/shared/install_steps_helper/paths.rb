# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      private

      sig { params(node: RuboCop::AST::DstrNode).returns(T.nilable(InstallStepPath)) }
      def dstr_permission_path(node)
        children = node.child_nodes
        return if children.empty?

        base = interpolated_path_base(children.first)
        children = children.drop(1) if base
        return if children.empty? || !children.first.str_type?

        first_content = T.cast(children.first, RuboCop::AST::StrNode).str_content
        if base
          return unless first_content.start_with?("/")

          first_content = first_content.delete_prefix("/")
        elsif !first_content.start_with?("/", "~/")
          return
        end

        path = +first_content
        source = +first_content.dump.delete_prefix('"').delete_suffix('"')
        valid_children = children.drop(1).all? do |child|
          if child.str_type?
            content = T.cast(child, RuboCop::AST::StrNode).str_content
            path << content
            source << content.dump.delete_prefix('"').delete_suffix('"')
            true
          elsif child.begin_type? && allowed_step_template_node?(child)
            # `child.source` already carries the `#{}` delimiters.
            path << child.source
            source << child.source
            true
          else
            false
          end
        end
        return unless valid_children

        InstallStepPath.new(path:, base:, source: "\"#{source}\"")
      end

      sig { params(node: RuboCop::AST::Node).returns(T.nilable(Symbol)) }
      def interpolated_path_base(node)
        return unless node.begin_type?
        return if node.child_nodes.length != 1

        value = node.child_nodes.first
        return :homebrew_prefix if value.const_type? && value.const_name == "HOMEBREW_PREFIX"
        return unless value.send_type?

        send_node = T.cast(value, RuboCop::AST::SendNode)
        return if send_node.receiver || send_node.arguments.present?

        send_node.method_name if [:appdir, :staged_path].include?(send_node.method_name)
      end

      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(InstallStepPath)) }
      def install_step_path(node)
        return if node.nil?
        return install_step_path(node.child_nodes.first) if node.begin_type? && node.child_nodes.length == 1

        return InstallStepPath.new(path: T.cast(node, RuboCop::AST::StrNode).str_content, base: nil) if node.str_type?
        return unless node.send_type?

        send_node = T.cast(node, RuboCop::AST::SendNode)
        return if send_node.method_name != :/ || send_node.arguments.length != 1

        path_node = send_node.arguments.first
        return unless path_node&.str_type?
        return unless (base = install_step_path_base(send_node.receiver))

        InstallStepPath.new(path: T.cast(path_node, RuboCop::AST::StrNode).str_content, base:)
      end

      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(Symbol)) }
      def install_step_path_base(node)
        return if node.nil?
        return :homebrew_prefix if node.const_type? && node.const_name == "HOMEBREW_PREFIX"
        return unless node.send_type?

        send_node = T.cast(node, RuboCop::AST::SendNode)
        return if send_node.receiver

        base = send_node.method_name
        base if [:appdir, :etc, :home, :opt_prefix, :pkgetc, :prefix, :staged_path, :var].include?(base)
      end

      sig { params(path: InstallStepPath).returns(T::Boolean) }
      def relative_install_step_path?(path)
        path.base.nil? && !absolute_install_step_path?(path)
      end

      sig { params(path: InstallStepPath).returns(T::Boolean) }
      def absolute_install_step_path?(path)
        path.path.start_with?("/", "~/")
      end

      sig { params(path: InstallStepPath).returns(String) }
      def install_step_path_source(path)
        path.source || path.path.inspect
      end

      sig { params(path: InstallStepPath, base: Symbol, keyword: Symbol).returns(String) }
      def install_step_path_keywords(path, base:, keyword:)
        keyword_source = install_step_path_keyword(path, base:, keyword:)
        keyword_source ? ", #{keyword_source}" : ""
      end

      sig { params(path: InstallStepPath, base: Symbol, keyword: Symbol).returns(T.nilable(String)) }
      def install_step_path_keyword(path, base:, keyword:)
        return if path.base.nil? || path.base == base

        "#{keyword}: :#{path.base}"
      end

      sig { params(kwargs: T::Array[String]).returns(String) }
      def install_step_kwargs(kwargs)
        kwargs.empty? ? "" : ", #{kwargs.join(", ")}"
      end
    end
  end
end
