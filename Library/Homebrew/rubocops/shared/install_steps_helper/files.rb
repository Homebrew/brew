# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      private

      sig {
        params(
          path:         T.nilable(InstallStepPath),
          default_base: Symbol,
        ).returns(T.nilable(String))
      }
      def mkdir_step_line(path, default_base)
        return if path.nil? || relative_install_step_path?(path)

        keywords = install_step_path_keywords(path, base: default_base, keyword: :base)
        "mkdir_p #{install_step_path_source(path)}#{keywords}"
      end

      sig {
        params(
          path:         T.nilable(InstallStepPath),
          default_base: Symbol,
        ).returns(T.nilable(String))
      }
      def touch_step_line(path, default_base)
        return if path.nil? || relative_install_step_path?(path)

        keywords = install_step_path_keywords(path, base: default_base, keyword: :base)
        "touch #{install_step_path_source(path)}#{keywords}"
      end

      sig {
        params(
          source:              T.nilable(InstallStepPath),
          target:              T.nilable(InstallStepPath),
          default_source_base: Symbol,
          default_target_base: Symbol,
        ).returns(T.nilable(String))
      }
      def move_step_line(source, target, default_source_base, default_target_base)
        return if source.nil? || target.nil?
        return if relative_install_step_path?(source) || relative_install_step_path?(target)

        kwargs = [
          install_step_path_keyword(source, base: default_source_base, keyword: :source_base),
          install_step_path_keyword(target, base: default_target_base, keyword: :target_base),
        ].compact
        "move #{install_step_path_source(source)}, #{install_step_path_source(target)}#{install_step_kwargs(kwargs)}"
      end

      sig {
        params(
          overwrite:           T::Boolean,
          source:              T.nilable(InstallStepPath),
          target:              T.nilable(InstallStepPath),
          default_source_base: Symbol,
          default_target_base: Symbol,
        ).returns(T.nilable(String))
      }
      def symlink_step_line(overwrite, source, target, default_source_base, default_target_base)
        return if source.nil? || target.nil?
        return if relative_install_step_path?(target)

        source_keyword = if relative_install_step_path?(source)
          "source_base: :relative"
        else
          install_step_path_keyword(source, base: default_source_base, keyword: :source_base)
        end
        kwargs = [
          source_keyword,
          install_step_path_keyword(target, base: default_target_base, keyword: :target_base),
          ("overwrite: true" if overwrite),
        ].compact
        "symlink #{install_step_path_source(source)}, #{install_step_path_source(target)}" \
          "#{install_step_kwargs(kwargs)}"
      end

      sig {
        params(
          path:         T.nilable(InstallStepPath),
          content_node: RuboCop::AST::Node,
          default_base: Symbol,
        ).returns(T.nilable(String))
      }
      def write_step_line(path, content_node, default_base)
        return if path.nil? || relative_install_step_path?(path)

        kwargs = [
          install_step_path_keyword(path, base: default_base, keyword: :base),
        ].compact
        return unless (content_source = write_content_source(content_node, kwargs))

        "write_file #{install_step_path_source(path)}, #{content_source}"
      end

      sig { params(content_node: RuboCop::AST::Node, kwargs: T::Array[String]).returns(T.nilable(String)) }
      def write_content_source(content_node, kwargs)
        return unless content_node.str_type?
        unless content_node.loc.respond_to?(:heredoc_end)
          return "#{content_node.source}#{install_step_kwargs(kwargs)}"
        end

        heredoc_end = content_node.loc.heredoc_end
        return "#{content_node.source}#{install_step_kwargs(kwargs)}" if heredoc_end.nil?

        heredoc_source = ::Parser::Source::Range.new(content_node.loc.expression.source_buffer,
                                                     content_node.loc.expression.end_pos, heredoc_end.end_pos).source
        "#{content_node.loc.expression.source}#{install_step_kwargs(kwargs)}#{heredoc_source}"
      end
    end
  end
end
