# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      sig {
        params(
          after_name:  Symbol,
          new_stanzas: T::Array[[Symbol, T.any(Numeric, String, Symbol)]],
          parent:      T.nilable(Node),
        ).void
      }
      def add_stanzas_after(after_name, new_stanzas, parent: nil)
        return if new_stanzas.empty?

        preceding_component = if parent
          matching_stanzas(body_children(T.cast(parent, BlockNode).body), after_name).last
        else
          stanza(after_name)
        end
        raise "Could not find '#{after_name}' stanza!" if preceding_component.blank?

        preceding_expr = preceding_component.location.expression
        processed_source.comments.each do |comment|
          comment_expr = comment.location.expression
          distance = comment_expr.first_line - preceding_expr.last_line
          case distance
          when 0
            if comment_expr.last_line > preceding_expr.last_line ||
               comment_expr.end_pos > preceding_expr.end_pos
              preceding_expr = comment_expr
            end
          when 1
            preceding_expr = comment_expr
          end
        end
        text = new_stanzas.map do |stanza_name, value|
          stanza = stanza_text(stanza_name, value, indent: preceding_component.source_range.column)
          "\n#{stanza}"
        end.join
        tree_rewriter.insert_after(preceding_expr, text)
      end

      sig { params(name: Symbol, value: T.any(Numeric, String, Symbol), type: T.nilable(Symbol)).void }
      def add_stanza(name, value, type: nil)
        preceding_component = if children.length > 1
          children.reduce do |previous_child, current_child|
            if formula_component_before_target?(current_child,
                                                target_name: name,
                                                target_type: type)
              next current_child
            else
              break previous_child
            end
          end
        else
          children.first
        end
        preceding_component = preceding_component.last_argument if preceding_component.is_a?(SendNode)

        preceding_expr = preceding_component.location.expression
        processed_source.comments.each do |comment|
          comment_expr = comment.location.expression
          distance = comment_expr.first_line - preceding_expr.first_line
          case distance
          when 0
            if comment_expr.last_line > preceding_expr.last_line ||
               comment_expr.end_pos > preceding_expr.end_pos
              preceding_expr = comment_expr
            end
          when 1
            preceding_expr = comment_expr
          end
        end

        stanza = stanza_text(name, value, indent: 2)
        tree_rewriter.insert_after(preceding_expr, "\n#{stanza}")
      end

      private

      sig { params(node: Node, target_name: Symbol, target_type: T.nilable(Symbol)).returns(T::Boolean) }
      def formula_component_before_target?(node, target_name:, target_type: nil)
        FORMULA_COMPONENT_PRECEDENCE_LIST.each do |components|
          return false if components.any? do |component|
            component_match?(component_name: component[:name],
                             component_type: component[:type],
                             target_name:,
                             target_type:)
          end
          return true if components.any? do |component|
            call_node_match?(node, name: component[:name], type: component[:type])
          end
        end

        false
      end
    end
  end
end
