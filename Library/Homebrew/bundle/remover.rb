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
        require "utils/ruby"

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

        parsed = Prism.parse(content)
        edits = T.let({}, T::Hash[Prism::Location, T.nilable(String)])
        comments = parsed.comments.to_h { |comment| [comment.location.start_line, comment.location] }
        record_entries(parsed.value, entry_types, names, comments, edits)
        new_content = ::Utils::Ruby.replace_statements(content, parsed.value, edits)

        if content.chomp == new_content.chomp &&
           type == :none &&
           args.any? { |arg| possible_names(arg, raise_error: false).count > 1 }
          opoo "No matching entries found in Brewfile. Try again with `--formula` to match formula " \
               "aliases and old formula names."
          return
        end

        path = Dumper.brewfile_path(global:, file:)
        new_content << "\n" unless new_content.end_with?("\n")
        unless Prism.parse_success?(new_content)
          raise "Removing these entries would leave invalid Ruby syntax in #{path}."
        end

        Dumper.write_file path, new_content
      end

      sig {
        params(
          node:           Prism::Node,
          entry_types:    T::Array[Symbol],
          names:          T::Array[String],
          comments:       T::Hash[Integer, Prism::Location],
          edits:          T::Hash[Prism::Location, T.nilable(String)],
          statement:      T::Boolean,
          endless_method: T::Boolean,
        ).void
      }
      def self.record_entries(node, entry_types, names, comments, edits, statement: false, endless_method: false)
        name = entry_name(node, entry_types)
        if name && names.include?(name)
          removal = node.location
          edits[removal] = ("nil" unless statement)
          comment = comments[removal.start_line - 1] if removal.start_line_slice.blank?
          description = comment.slice[/\A#\s+(.+)\z/, 1] if comment && comment.start_line_slice.blank?
          edits[comment] = nil if comment && description && find_formula_or_cask(name)&.desc == description
          return
        end

        node.compact_child_nodes.each do |child|
          # An endless method needs a body, so an entry there is replaced rather than removed.
          record_entries(child, entry_types, names, comments, edits,
                         statement:      node.is_a?(Prism::StatementsNode) && !endless_method,
                         endless_method: node.is_a?(Prism::DefNode) && !node.equal_loc.nil?)
        end
      end

      sig { params(node: Prism::Node, entry_types: T::Array[Symbol]).returns(T.nilable(String)) }
      def self.entry_name(node, entry_types)
        case node
        when Prism::IfNode, Prism::UnlessNode, Prism::WhileNode, Prism::UntilNode
          # A postfix condition starts at its body.
          body = node.statements
          return if !body || body.location.start_offset != node.location.start_offset

          entry_name(body.body.fetch(0), entry_types) if body.body.one?
        when Prism::CallNode
          return if node.receiver || entry_types.exclude?(node.name)

          argument = node.arguments&.arguments&.first
          argument.unescaped if argument.is_a?(Prism::StringNode)
        end
      end

      sig { params(formula_name: String, raise_error: T::Boolean).returns(T::Array[String]) }
      def self.possible_names(formula_name, raise_error: true)
        formula = find_formula_or_cask(formula_name, raise_error:)
        return [] if formula.nil? || !formula.is_a?(Formula)

        [formula_name, formula.name, formula.full_name, *formula.aliases, *formula.oldnames].compact.uniq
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
