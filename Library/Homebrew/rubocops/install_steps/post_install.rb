# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class InstallSteps
        private

        sig {
          params(
            post_install_method:      T.nilable(RuboCop::AST::Node),
            post_install_steps_block: T.nilable(RuboCop::AST::BlockNode),
            formula_body:             RuboCop::AST::Node,
            formula_class:            String,
          ).returns(T::Boolean)
        }
        def autocorrect_post_install_method?(post_install_method, post_install_steps_block, formula_body,
                                             formula_class)
          return false if post_install_method.nil?
          return false unless post_install_method.def_type?

          post_install_def = T.cast(post_install_method, RuboCop::AST::DefNode)
          return false if post_install_steps_block && post_install_steps_block.loc.line > post_install_def.loc.line

          step_nodes = T.let({}, T::Hash[RuboCop::AST::Node, T::Array[String]])
          removable_methods = T.let([], T::Array[RuboCop::AST::Node])
          direct_nodes = direct_install_step_nodes(post_install_def.body)
          add_postgresql_step_nodes(direct_nodes, formula_body, step_nodes, removable_methods)
          if formula_class.match?(MYSQL_FORMULA_CLASS_REGEX)
            add_mysql_step_nodes(direct_nodes, formula_body, step_nodes)
          end
          add_mysql_data_step_nodes(direct_nodes, step_nodes, MARIADB_INITIALISE_SOURCE, :mariadb)
          direct_nodes.each do |node|
            case normalised_install_step_source(node)
            when POSTGRESQL_LINK_DIR_SOURCE
              step_nodes[node] = [
                "symlink_tree \"include/postgresql\", \"include/{{formula_name}}\"",
                "symlink_tree \"lib/postgresql\", \"lib/{{formula_name}}\"",
                "symlink_tree \"share/postgresql\", \"share/{{formula_name}}\"",
              ]
            when POSTGRESQL_LINK_CHILDREN_SOURCE
              step_nodes[node] = ["symlink_children \"bin\", suffix: \"-{{version.major}}\""]
            end
          end
          (0...(direct_nodes.length - 1)).each do |index|
            remove_node = direct_nodes.fetch(index)
            symlink_node = direct_nodes.fetch(index + 1)
            next if normalised_install_step_source(remove_node) != CERTIFICATE_REMOVE_SOURCE
            next if normalised_install_step_source(symlink_node) != CERTIFICATE_INSTALL_SYMLINK_SOURCE

            step_nodes[remove_node] = []
            step_nodes[symlink_node] = [<<~RUBY.chomp]
              symlink "cert.pem", "cert.pem",
                      source_formula: "ca-certificates",
                      source_base: :formula_pkgetc,
                      target_base: :pkgetc,
                      overwrite: true
            RUBY
          end
          unless step_nodes.empty?
            step_lines = step_nodes.sort_by { |node, _| node.source_range.begin_pos }.flat_map(&:last)
            remaining_nodes = direct_nodes.reject { |node| step_nodes.key?(node) }
            add_offense(post_install_def,
                        message: format(SIMPLE_STEP_CONVERSION_MSG, steps_block: "post_install_steps")) do |corrector|
              if post_install_steps_block
                append_install_step_lines(corrector, post_install_steps_block, step_lines)
              else
                column = post_install_def.source_range.column
                source = install_steps_block_source(:post_install_steps, step_lines, column)
                if remaining_nodes.empty?
                  corrector.replace(post_install_def, source)
                else
                  indentation = " " * column
                  corrector.insert_before(post_install_def, "#{source}\n\n#{indentation}")
                end
              end

              if post_install_steps_block || remaining_nodes.present?
                remove_step_nodes(corrector, direct_nodes, step_nodes)
                if remaining_nodes.empty?
                  corrector.remove(range_with_surrounding_space(range: post_install_def.source_range, side: :left))
                end
              end
              removable_methods.each do |method|
                corrector.remove(range_with_surrounding_space(range: method.source_range, side: :left))
              end
            end
            return true
          end

          return false if post_install_steps_block

          step_lines = simple_install_step_lines(post_install_def.body,
                                                 default_base:        :var,
                                                 default_source_base: :prefix,
                                                 default_target_base: :prefix)
          return false if step_lines.blank?

          add_offense(post_install_method,
                      message: format(SIMPLE_STEP_CONVERSION_MSG, steps_block: "post_install_steps")) do |corrector|
            corrector.replace(
              post_install_method,
              install_steps_block_source(:post_install_steps, step_lines, post_install_method.source_range.column),
            )
          end
          true
        end

        sig {
          params(corrector: RuboCop::Cop::Corrector, direct_nodes: T::Array[RuboCop::AST::Node],
                 step_nodes: T::Hash[RuboCop::AST::Node, T::Array[String]])
            .void
        }
        def remove_step_nodes(corrector, direct_nodes, step_nodes)
          matched_node_groups = direct_nodes.chunk_while do |left, right|
            step_nodes.key?(left) && step_nodes.key?(right)
          end
          matched_node_groups.select { |nodes| step_nodes.key?(nodes.fetch(0)) }.each do |nodes|
            first_range = range_by_whole_lines(nodes.fetch(0).source_range)
            last_range = range_by_whole_lines(nodes.fetch(-1).source_range, include_final_newline: true)
            range = ::Parser::Source::Range.new(processed_source.buffer, first_range.begin_pos,
                                                last_range.end_pos)
            prefix = processed_source.buffer.source[...range.begin_pos]
            preceding_blank_lines = prefix[/\n(?:[ \t]*\n)+\z/].to_s.length
            preceding_blank_lines -= 1 if preceding_blank_lines.positive?
            blank_lines = processed_source.buffer.source[range.end_pos..].to_s[/\A(?:[ \t]*\n)*/].to_s
            corrector.remove(range.adjust(begin_pos: -preceding_blank_lines, end_pos: blank_lines.length))
          end
        end
      end
    end
  end
end
