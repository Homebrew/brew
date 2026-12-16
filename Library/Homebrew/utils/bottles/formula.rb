# typed: strict
# frozen_string_literal: true

module Utils
  module Bottles
    # Strip bottle declarations from the copy of a formula saved in a keg or extracted from a tap.
    sig { params(source: String, class_name: String).returns(String) }
    def self.without_bottle_stanza(source, class_name)
      return source unless source.include?("bottle")

      require "on_system"
      require "prism"
      require "utils/ruby"

      parsed = Prism.parse(source)
      return source unless parsed.success?

      nodes = T.let([], T::Array[Prism::Node])
      parsed.value.statements.body.grep(Prism::ClassNode).each do |definition|
        body = definition.body
        nodes << body if body && definition.constant_path.slice == class_name
      end
      return source if nodes.empty?

      edits = T.let({}, T::Hash[Prism::Location, T.nilable(String)])
      while (node = nodes.pop)
        if bottle_declaration?(node)
          edits[node.location] = nil
          next
        end

        operands = case node
        when Prism::AndNode, Prism::OrNode then [node.right]
        when Prism::RescueModifierNode then [node.expression, node.rescue_expression]
        when Prism::IfNode
          [node.statements, node.subsequent&.statements].compact.flat_map(&:body) if node.then_keyword == "?"
        end
        if operands
          operands.each do |operand|
            if bottle_declaration?(operand)
              edits[operand.location] = "nil"
            else
              nodes << operand
            end
          end
          next
        end

        case node
        when Prism::StatementsNode, Prism::ParenthesesNode, Prism::ElseNode,
             Prism::BeginNode, Prism::EnsureNode
          nodes.concat(node.compact_child_nodes)
        when Prism::IfNode, Prism::RescueNode
          nodes.concat([node.statements, node.subsequent].compact)
        when Prism::UnlessNode
          nodes.concat([node.statements, node.else_clause].compact)
        when Prism::CaseNode, Prism::CaseMatchNode
          nodes.concat([*node.conditions, node.else_clause].compact)
        when Prism::WhenNode, Prism::InNode, Prism::ForNode, Prism::WhileNode, Prism::UntilNode
          statements = node.statements
          nodes << statements if statements
        when Prism::CallNode
          next if node.receiver

          if node.name == :stable || OnSystem::BLOCK_NAMES.include?(node.name)
            block = node.block
            nodes.concat(block.compact_child_nodes) if block.is_a?(Prism::BlockNode)
          end
        end
      end
      Utils::Ruby.replace_statements(source, parsed.value, edits, remove_blank_line: true)
    end

    # Load only the installed tap formula named by bottle metadata.
    sig { params(name: String, path: String).returns(Formula) }
    def self.formula_from_bottle_metadata(name, path)
      tap, formula_name = Tap.with_formula_name(name) || [CoreTap.instance, name]
      metadata_path = Pathname(path)
      error = "Bottle metadata for #{name} must reference its installed tap formula."
      raise UsageError, error if metadata_path.each_filename.include?("..")

      formula_path = Utils::Path.tap_package_path(HOMEBREW_REPOSITORY/metadata_path, :formula)
      raise UsageError, error if !formula_path || Tap.from_path(formula_path) != tap

      real_path = formula_path.realpath
      if formula_path.basename(".rb").to_s != formula_name || real_path.basename(".rb").to_s != formula_name ||
         real_path.ascend.exclude?(tap.path.realpath)
        raise UsageError, error
      end

      Formulary.from_path(formula_path)
    rescue Errno::ENOENT, Errno::ELOOP
      raise UsageError, error
    end

    sig { params(node: Prism::Node).returns(T::Boolean) }
    def self.bottle_declaration?(node)
      return bottle_declaration?(node.expression) if node.is_a?(Prism::RescueModifierNode)

      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :bottle &&
        (!node.block.nil? || node.arguments&.arguments&.first.is_a?(Prism::SymbolNode))
    end
    private_class_method :bottle_declaration?
  end
end
