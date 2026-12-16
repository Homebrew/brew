# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      sig { params(block_name: Symbol, step_lines: T::Array[String], indent: Integer).returns(String) }
      def install_steps_block_source(block_name, step_lines, indent)
        block_indent = " " * indent
        [
          "#{block_name} do",
          *indented_install_step_lines(step_lines, indent + 2),
          "#{block_indent}end",
        ].join("\n")
      end

      sig {
        params(
          corrector:  RuboCop::Cop::Corrector,
          block_node: RuboCop::AST::BlockNode,
          step_lines: T::Array[String],
        ).void
      }
      def append_install_step_lines(corrector, block_node, step_lines)
        block_indent = block_node.source_range.column
        step_source = indented_install_step_lines(step_lines, block_indent + 2).join("\n")
        indentation = " " * block_indent
        corrector.insert_before(block_node.loc.end, "#{step_source.delete_prefix(indentation)}\n#{indentation}")
      end

      sig { params(body_node: T.nilable(RuboCop::AST::Node)).returns(T::Array[RuboCop::AST::Node]) }
      def direct_install_step_nodes(body_node)
        return [] if body_node.nil?

        body_node.begin_type? ? body_node.child_nodes : [body_node]
      end

      sig { params(node: RuboCop::AST::Node).returns(String) }
      def normalised_install_step_source(node)
        node.source.lines.reject { |line| line.lstrip.start_with?("#") }.join.gsub(/\s+/, " ").strip
      end

      private

      sig { params(step_lines: T::Array[String], indent: Integer).returns(T::Array[String]) }
      def indented_install_step_lines(step_lines, indent)
        indentation = " " * indent
        step_lines.flat_map do |step_line|
          if step_line.include?("<<~")
            ["#{indentation}#{step_line}"]
          else
            step_line.lines(chomp: true).map { |line| "#{indentation}#{line}" }
          end
        end
      end
    end
  end
end
