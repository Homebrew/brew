# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      class ArrayAlphabetization < Base
        extend AutoCorrector

        # Cask DSL calls have no receiver, so they are never `csend` nodes.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          return unless [:conflicts_with, :uninstall, :zap].include?(node.method_name)

          node.each_descendant(:pair).each do |pair|
            symbols = pair.child_nodes.grep(RuboCop::AST::SymbolNode).map(&:value)
            next if symbols.intersect?([:signal, :script, :early_script, :args, :input])

            pair.each_descendant(:array).grep(RuboCop::AST::ArrayNode).each do |array|
              check_array(array)
            end
          end
        end

        sig { params(array: RuboCop::AST::ArrayNode).void }
        def check_array(array)
          if array.values.length == 1
            add_offense(array, message: "Avoid single-element arrays by removing the []") do |corrector|
              corrector.replace(array, array.values.fetch(0).source.to_s)
            end
          end

          return if array.values.length <= 1

          if array.single_line?
            add_offense(array, message: "Put each array element on its own line") do |corrector|
              parent = array.parent
              indentation = if parent&.pair_type? && parent.right_sibling
                " " * parent.loc.column
              else
                array.source_range&.source_line.to_s[/\A */]
              end
              separator = array.percent_literal? ? "" : ","
              elements = array.values.map { |element| "#{indentation}  #{element.source}#{separator}\n" }.join
              corrector.replace(array,
                                "#{array.loc.begin&.source}\n#{elements}#{indentation}#{array.loc.end&.source}")
            end
            return
          end

          sorted_array = sort_array(array.source.to_s.split("\n")).join("\n")

          return if array.source == sorted_array

          add_offense(array, message: "The array elements should be ordered alphabetically") do |corrector|
            corrector.replace(array, sorted_array)
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        sig { params(source: T::Array[String]).returns(T::Array[String]) }
        def sort_array(source)
          # Combine each comment with the line(s) below so that they remain in the same relative location
          combined_source = source.each_with_index.filter_map do |line, index|
            next if line.blank?
            next if line.strip.start_with?("#")

            next recursively_find_comments(source, index, line)
          end

          # Separate the lines into those that should be sorted and those that should not
          # i.e. skip the opening and closing brackets of the array.
          to_sort, to_keep = combined_source.partition { |line| !line.include?("[") && !line.include?("]") }

          # Sort the lines that should be sorted
          to_sort.sort! do |a, b|
            a_non_comment = a.split("\n").reject { |line| line.strip.start_with?("#") }.fetch(0)
            b_non_comment = b.split("\n").reject { |line| line.strip.start_with?("#") }.fetch(0)
            a_non_comment.strip.downcase <=> b_non_comment.strip.downcase ||
              raise("Expected non-comment lines to be present")
          end

          # Merge the sorted lines and the unsorted lines, preserving the original positions of the unsorted lines
          combined_source.map do |line|
            next line if to_keep.include?(line)

            to_sort.shift || raise("Expected to_sort to be present")
          end
        end

        sig { params(source: T::Array[String], index: Integer, line: String).returns(String) }
        def recursively_find_comments(source, index, line)
          if source.fetch(index - 1).strip.start_with?("#")
            previous_line = source[index - 1]
            return recursively_find_comments(source, index - 1, "#{previous_line}\n#{line}")
          end

          line
        end
      end
    end
  end
end
