# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      sig { params(name: String).returns(BlockNode) }
      def resource(name)
        possible_resource_stanzas = if stanza(:stable, type: :block_call).present?
          # Needed resource block may be either in `stable` or in formula body, hence appending
          # `children` nodes
          stable_children + children
        else
          children
        end
        resource = matching_stanzas(possible_resource_stanzas, :resource, type: :block_call).find do |resource_node|
          T.cast(resource_node, BlockNode).send_node.first_argument&.str_content == name
        end
        raise "Could not find resource '#{name}' block!" if resource.blank?

        T.cast(resource, BlockNode)
      end

      sig {
        params(
          resource_name: String,
          name:          Symbol,
          value:         T.any(Numeric, String, Symbol),
          old_value:     T.nilable(T.any(Numeric, String, Symbol)),
        ).void
      }
      def replace_resource_stanza_value(resource_name, name, value, old_value: nil)
        replace_stanza_value(resource_stanza(resource_name, name, old_value:), value)
      end

      sig {
        params(
          resource_name: String,
          name:          Symbol,
          key:           Symbol,
          value:         T.any(Numeric, String, Symbol),
        ).void
      }
      def replace_resource_stanza_hash_value(resource_name, name, key, value)
        replace_stanza_hash_value(resource_stanza(resource_name, name), key, value)
      end

      sig { params(resource_name: String, name: Symbol).returns(T::Boolean) }
      def resource_stanza?(resource_name, name)
        matching_stanzas(body_children(resource(resource_name).body), name).present?
      end

      sig {
        params(
          resource_section:   String,
          replace_existing:   T::Boolean,
          preserve_livecheck: T::Boolean,
        ).returns(T.nilable(Symbol))
      }
      def replace_resource_stanzas(resource_section, replace_existing: true, preserve_livecheck: false)
        resource_section = resource_section.gsub(/^(?!$)/, "  ") unless resource_section.match?(/\A\n* +/)

        if replace_existing
          test_node = stanza(:test, type: :block_call)
          resource_nodes = stanzas(:resource, type: :block_call).filter_map do |node|
            node = T.cast(node, BlockNode)
            next if test_node.present? && node.source_range.begin_pos > test_node.source_range.begin_pos

            next if preserve_livecheck &&
                    matching_stanzas(body_children(node.body), :livecheck, type: :block_call).present?

            node
          end

          groups = T.let([], T::Array[T::Array[BlockNode]])
          resource_nodes.each do |resource_node|
            previous_group = groups.last
            if previous_group
              previous_end = whole_line_range(previous_group.fetch(-1).source_range).end_pos
              current_start = resource_node.source_range.begin_pos - resource_node.source_range.column
              contiguous = formula_contents[previous_end...current_start].to_s.lines.all? do |line|
                line.strip.empty? || line.strip.start_with?("# RESOURCE-ERROR:")
              end
            end

            if previous_group && contiguous
              previous_group << resource_node
            else
              groups << [resource_node]
            end
          end
          return :multiple_groups if groups.length > 1

          if (group = groups.first)
            # Include any `# RESOURCE-ERROR:` comments directly above the first resource.
            first_range = group.fetch(0).source_range
            loop do
              line_start = first_range.begin_pos - first_range.column
              previous_comments = processed_source.comments.select do |comment|
                comment.location.expression.end_pos <= line_start &&
                  comment.text.start_with?("# RESOURCE-ERROR:")
              end
              previous_comment = previous_comments.max_by { |comment| comment.location.expression.end_pos }
              break if previous_comment.blank?

              comment_range = previous_comment.location.expression
              break unless formula_contents[comment_range.end_pos...line_start].to_s.lines.all? do |line|
                line.strip.empty?
              end

              first_range = T.cast(first_range.with(begin_pos: comment_range.begin_pos), Parser::Source::Range)
            end
            last_range = whole_line_range(group.fetch(-1).source_range, include_following_blank_lines: true)
            group_range = first_range.with(
              begin_pos: first_range.begin_pos - first_range.column,
              end_pos:   last_range.end_pos,
            )
            tree_rewriter.replace(group_range, resource_section)
            return
          end
        end

        install_node = children.find { |child| child.def_type? && T.cast(child, DefNode).method_name == :install }
        install_node = T.cast(install_node, T.nilable(DefNode))
        raise "Could not find 'install' method!" if install_node.blank?

        tree_rewriter.insert_before(whole_line_range(install_node.source_range), resource_section)
        nil
      end

      private

      sig {
        params(
          resource_name: String,
          name:          Symbol,
          old_value:     T.nilable(T.any(Numeric, String, Symbol)),
        ).returns(Node)
      }
      def resource_stanza(resource_name, name, old_value: nil)
        stanza_node = matching_stanzas(body_children(resource(resource_name).body), name).find do |node|
          old_value.nil? || literal_value(T.cast(node, T.any(SendNode, BlockNode)).first_argument) == old_value
        end
        raise "Could not find '#{name}' stanza in resource '#{resource_name}'!" if stanza_node.blank?

        stanza_node
      end
    end
  end
end
