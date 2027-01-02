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
        return if (block_end = block_node.loc.end).nil?

        block_indent = node_range(block_node).column
        step_source = indented_install_step_lines(step_lines, block_indent + 2).join("\n")
        indentation = " " * block_indent
        corrector.insert_before(block_end, "#{step_source.delete_prefix(indentation)}\n#{indentation}")
      end

      sig { params(node: RuboCop::AST::Node).returns(String) }
      def normalised_install_step_source(node)
        node.source.to_s.lines.reject { |line| line.lstrip.start_with?("#") }.join.gsub(/\s+/, " ").strip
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
