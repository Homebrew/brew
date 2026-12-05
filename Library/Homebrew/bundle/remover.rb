# typed: strict
# frozen_string_literal: true

require "utils/output"

module Homebrew
  module Bundle
    module Remover
      extend ::Utils::Output::Mixin

      sig { params(args: String, type: Symbol, global: T::Boolean, file: T.nilable(String)).void }
      def self.remove(*args, type:, global:, file:)
        require "bundle/brewfile"
        require "bundle/dumper"
        require "bundle/package_types"
        require "prism"

        brewfile = Brewfile.read(global:, file:)
        content = brewfile.input
        entry_types = if type == :none
          Homebrew::Bundle.package_types.map(&:type)
        else
          [type]
        end
        names = args.flat_map do |arg|
          if type == :brew
            possible_names(arg)
          else
            [arg]
          end
        end

        entries = T.let({}, T::Hash[Integer, [Integer, String]])
        record_entries(Prism.parse(content).value, entry_types, names, entries)
        new_lines = T.let([], T::Array[String])
        last_removed_line = T.let(0, Integer)

        content.split("\n").compact.each.with_index(1) do |line, line_number|
          next if line_number <= last_removed_line

          if (entry = entries[line_number])
            last_removed_line, name = entry
            remove_package_description_comment(new_lines, name)
          else
            new_lines << line
          end
        end

        new_content = "#{new_lines.join("\n")}\n"

        if content.chomp == new_content.chomp &&
           type == :none &&
           args.any? { |arg| possible_names(arg, raise_error: false).count > 1 }
          opoo "No matching entries found in Brewfile. Try again with `--formula` to match formula " \
               "aliases and old formula names."
          return
        end

        path = Dumper.brewfile_path(global:, file:)
        Dumper.write_file path, new_content
      end

      sig {
        params(
          node:        Prism::Node,
          entry_types: T::Array[Symbol],
          names:       T::Array[String],
          entries:     T::Hash[Integer, [Integer, String]],
        ).returns(Integer)
      }
      def self.record_entries(node, entry_types, names, entries)
        end_line = node.location.end_line
        last_lines = node.compact_child_nodes.map { |child| record_entries(child, entry_types, names, entries) }
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode, Prism::XStringNode, Prism::InterpolatedXStringNode
          # A heredoc's body and terminator are after the end of its location.
          closing_line = node.closing_loc&.start_line
          last_lines << closing_line if closing_line
        end
        last_line = [end_line, *last_lines].max || end_line
        if node.is_a?(Prism::CallNode) && node.receiver.nil? && entry_types.include?(node.name)
          argument = node.arguments&.arguments&.first
          if argument.is_a?(Prism::StringNode) && names.include?(name = argument.unescaped)
            entries[node.location.start_line] = [last_line, name]
          end
        end
        last_line
      end

      sig { params(formula_name: String, raise_error: T::Boolean).returns(T::Array[String]) }
      def self.possible_names(formula_name, raise_error: true)
        formula = find_formula_or_cask(formula_name, raise_error:)
        return [] if formula.nil? || !formula.is_a?(Formula)

        [formula_name, formula.name, formula.full_name, *formula.aliases, *formula.oldnames].compact.uniq
      end

      sig { params(lines: T::Array[String], package_name: String).void }
      def self.remove_package_description_comment(lines, package_name)
        comment = lines.last&.match(/^\s*#\s+(?<desc>.+)$/)&.[](:desc)
        return unless comment
        return if find_formula_or_cask(package_name)&.desc != comment

        lines.pop
      end

      sig { params(name: String, raise_error: T::Boolean).returns(T.nilable(T.any(Formula, ::Cask::Cask))) }
      def self.find_formula_or_cask(name, raise_error: false)
        formula = begin
          Formulary.factory(name)
        rescue FormulaUnavailableError
          raise if raise_error
        end

        return formula if formula.present?

        require "cask/cask_loader"

        begin
          ::Cask::CaskLoader.load(name)
        rescue ::Cask::CaskUnavailableError
          raise if raise_error
        end
      end
    end
  end
end
