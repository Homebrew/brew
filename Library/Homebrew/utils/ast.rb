# typed: strict
# frozen_string_literal: true

require "ast_constants"
require "on_system"
require "rubocop-ast"
require "rubocops/cask/constants/stanza"
require "url"

module Utils
  # Helper functions for editing Ruby files.
  # @requires_ancestor: ::Kernel
  module AST
    Node = RuboCop::AST::Node
    SendNode = RuboCop::AST::SendNode
    BlockNode = RuboCop::AST::BlockNode
    DefNode = RuboCop::AST::DefNode
    ProcessedSource = RuboCop::AST::ProcessedSource
    TreeRewriter = Parser::Source::TreeRewriter

    sig { params(body_node: T.nilable(Node)).returns(T::Array[Node]) }
    module_function def body_children(body_node)
      if body_node.blank?
        []
      elsif body_node.begin_type?
        body_node.child_nodes
      else
        [body_node]
      end
    end

    sig { params(name: Symbol, value: T.any(Numeric, String, Symbol), indent: T.nilable(Integer)).returns(String) }
    module_function def stanza_text(name, value, indent: nil)
      text = if value.is_a?(String)
        _, node = process_source(value)
        value if (node.is_a?(SendNode) || node.is_a?(BlockNode)) && node.method_name == name
      end
      text ||= "#{name} #{value.inspect}"
      text = text.gsub(/^(?!$)/, " " * indent) if indent && !text.match?(/\A\n* +/)
      text
    end

    sig { params(value: T.any(Numeric, String, Symbol)).returns(String) }
    module_function def ruby_literal(value)
      value.inspect
    end

    sig { params(node: T.nilable(Node)).returns(T.nilable(T.any(Numeric, String, Symbol))) }
    module_function def literal_value(node)
      return if node.nil?
      return node.str_content if node.str_type?
      return node.value if node.is_a?(RuboCop::AST::SymbolNode)
      return if !node.is_a?(RuboCop::AST::BasicLiteralNode) || !node.numeric_type?

      value = node.value
      value if value.is_a?(Numeric)
    end

    sig { params(node: T.any(Node, Parser::Source::Comment)).returns(Parser::Source::Range) }
    module_function def node_range(node)
      node.loc.expression || raise("`#{node.type}` node has no source range!")
    end

    sig { params(source: String).returns([ProcessedSource, T.nilable(Node)]) }
    module_function def process_source(source)
      ruby_version = Version.new(HOMEBREW_REQUIRED_RUBY_VERSION).major_minor.to_f
      processed_source = ProcessedSource.new(source, ruby_version)
      root_node = processed_source.ast
      [processed_source, root_node]
    end

    sig {
      params(
        component_name: Symbol,
        component_type: Symbol,
        target_name:    Symbol,
        target_type:    T.nilable(Symbol),
      ).returns(T::Boolean)
    }
    module_function def component_match?(component_name:, component_type:, target_name:, target_type: nil)
      component_name == target_name && (target_type.nil? || component_type == target_type)
    end

    sig { params(node: Node, name: Symbol, type: T.nilable(Symbol)).returns(T::Boolean) }
    module_function def call_node_match?(node, name:, type: nil)
      node_type = case node
      when SendNode then :method_call
      when BlockNode then :block_call
      else return false
      end

      component_match?(component_name: node.method_name,
                       component_type: node_type,
                       target_name:    name,
                       target_type:    type)
    end

    # Helper class for editing formulae.
    class FormulaAST
      extend Forwardable
      include AST

      BUMP_URL_ORIGIN = %r{\A(?i:https?|ftp)://[a-zA-Z0-9.:-]+(?=/|\z)}
      PYPI_RESOURCE = %r{\Aresource[ ]"[a-zA-Z0-9._+-]+"[ ]do
                           \n[ ]+url[ ]"https://files\.pythonhosted\.org/[-a-zA-Z0-9_./%+]+"
                           \n[ ]+sha256[ ]"[a-f0-9]{64}"\n[ ]+end\z}x

      delegate process: :tree_rewriter

      # Top-level nodes in the formula body.
      sig { returns(T::Array[Node]) }
      attr_reader :children

      sig { params(formula_contents: String).void }
      def initialize(formula_contents)
        @formula_contents = formula_contents
        processed_source, root_node = process_source(formula_contents)

        class_node = root_node if root_node.is_a?(RuboCop::AST::ClassNode)
        if root_node&.begin_type?
          nodes = root_node.child_nodes.grep(RuboCop::AST::ClassNode)
          class_node = if nodes.count > 1
            nodes.find { |n| n.parent_class&.const_name == "Formula" }
          else
            nodes.first
          end
        end

        raise "Could not find formula class!" if class_node.nil?

        children = body_children(class_node.body)
        raise "Formula class is empty!" if children.empty?

        @processed_source = T.let(processed_source, ProcessedSource)
        @children = T.let(children, T::Array[Node])
        @tree_rewriter = T.let(TreeRewriter.new(processed_source.buffer), TreeRewriter)
      end

      # Literal executable names used by shell commands in the formula's test.
      sig { returns(T::Array[[Symbol, String]]) }
      def test_commands
        scoped_nodes(conditionals: true).grep(BlockNode).flat_map do |test|
          next [] if !test.method?(:test) || test.send_node.receiver

          body = test.body
          next [] unless body

          body.each_node(:send).grep(SendNode).filter_map do |call|
            next if call.receiver || [:system, :shell_output, :pipe_output].exclude?(call.method_name)
            next unless (argument = call.first_argument)

            name = argument.each_node.with_object(+"") do |part, prefix|
              next if part.dstr_type?
              break unless part.str_type?

              word, whitespace, = part.str_content.to_s.partition(/\s/)
              prefix << word
              break prefix unless whitespace.empty?
            end
            [call.method_name, name] if name.present?
          end
        end.uniq
      end

      sig { returns(T.nilable(Node)) }
      def bottle_block
        stanza(:bottle, type: :block_call)
      end

      sig { params(name: Symbol, type: T.nilable(Symbol)).returns(T.nilable(Node)) }
      def stanza(name, type: nil)
        stanzas(name, type:).first
      end

      sig { params(name: Symbol, type: T.nilable(Symbol)).returns(T::Array[Node]) }
      def stanzas(name, type: nil)
        matching_stanzas(children, name, type:)
      end

      sig { params(bottle_output: String).void }
      def replace_bottle_block(bottle_output)
        replace_stanza(:bottle, bottle_output.chomp, type: :block_call)
      end

      sig { params(bottle_output: String).void }
      def add_bottle_block(bottle_output)
        add_stanza(:bottle, "\n#{bottle_output.chomp}", type: :block_call)
      end

      # Finds DSL calls regardless of their platform or enclosing scope.
      sig { params(name: Symbol).returns(T::Boolean) }
      def contains_call?(name)
        children.any? do |node|
          node.each_node(:send).grep(SendNode).any? do |call|
            call.method_name == name && call.receiver.nil?
          end
        end
      end

      sig { params(name: Symbol, replacement: T.any(Numeric, String, Symbol), type: T.nilable(Symbol)).void }
      def replace_stanza(name, replacement, type: nil)
        stanza_node = stanza(name, type:)
        raise "Could not find '#{name}' stanza!" if stanza_node.blank?

        tree_rewriter.replace(stanza_node.source_range, stanza_text(name, replacement, indent: 2).lstrip)
      end

      private

      sig { returns(String) }
      attr_reader :formula_contents

      sig { returns(ProcessedSource) }
      attr_reader :processed_source

      sig { returns(TreeRewriter) }
      attr_reader :tree_rewriter

      sig { params(nodes: T::Array[Node], name: Symbol, type: T.nilable(Symbol)).returns(T::Array[Node]) }
      def matching_stanzas(nodes, name, type: nil)
        nodes.select { |child| call_node_match?(child, name:, type:) }
      end
    end

    require_relative "ast/stable"
    require_relative "ast/bump"
    require_relative "ast/patches"
    require_relative "ast/removal"
    require_relative "ast/resources"
    require_relative "ast/insertion"
    require_relative "ast/ranges"

    # Helper class for editing casks.
    class CaskAST
      include AST

      # The `sha256` keys used on each architecture.
      ARCHES = T.let({ arm: [:arm, :arm64_linux], intel: [:intel, :x86_64, :x86_64_linux] }.freeze,
                     T::Hash[Symbol, T::Array[Symbol]])

      sig { params(cask_contents: String).void }
      def initialize(cask_contents)
        @cask_contents = cask_contents
        processed_source, root_node = process_source(cask_contents)
        cask_block = if root_node.is_a?(BlockNode) && root_node.method_name == :cask
          root_node
        elsif root_node&.begin_type?
          root_node.child_nodes.grep(BlockNode).find { |node| node.method_name == :cask }
        end

        raise "Could not find cask block!" if cask_block.nil?

        @processed_source = T.let(processed_source, ProcessedSource)
        @cask_block = T.let(cask_block, BlockNode)
        @tree_rewriter = T.let(TreeRewriter.new(processed_source.buffer), TreeRewriter)
      end

      sig { returns(String) }
      def process
        tree_rewriter.process
      end

      # The literal paths of artifact stanzas, including manual installers.
      sig { params(name: Symbol).returns(T::Array[String]) }
      def artifact_paths(name)
        stanzas(name).filter_map do |stanza|
          argument = stanza.first_argument
          if argument.is_a?(RuboCop::AST::HashNode)
            argument = argument.pairs.find { |pair| literal_value(pair.key) == :manual }&.value
          end
          argument.str_content if argument&.str_type?
        end
      end

      # The statements evaluated on each architecture and around the cask, the comments without their positions
      # and the source before and after all statements, as magic comments only work before them and parsing can
      # stop before the end of the file.
      sig { returns(T::Array[Object]) }
      def evaluated_statements
        statements = ARCHES.keys.map do |arch|
          evaluated = arch_nodes(arch).map do |node|
            # Other code may depend on its order and on whether it is in an `on_arm` or `on_intel` block.
            # Only `sha256` accepts values keyed by architecture.
            if !node.is_a?(SendNode) || node.receiver || [:version, :sha256].exclude?(node.method_name) ||
               !node.each_descendant.all? do |argument|
                 argument.type?(:str, :sym) || (node.method?(:sha256) && argument.type?(:hash, :pair))
               end
              next [node.each_ancestor(:any_block).count, node]
            end

            # A value for only this architecture is the same whether or not it is keyed by the architecture.
            [node.method_name, *release_arguments(node, arch).map do |key, value|
              [(key if literal_value(key) != arch), value]
            end]
          end
          # The order of adjacent literal `version` and `sha256` stanzas has no effect.
          evaluated.chunk_while { |*pair| pair.all? { |name, *| name.is_a?(Symbol) } }
                   .flat_map { |chunk| chunk.sort_by { |name, *| name.to_s } }
        end
        root_node = processed_source.ast || cask_block
        surroundings = body_children(root_node).flat_map do |node|
          node.equal?(cask_block) ? cask_block.children.first(2) : [node]
        end
        source = processed_source.buffer.source
        [*statements, surroundings, processed_source.comments.map(&:text),
         source[...node_range(root_node).begin_pos], source[node_range(root_node).end_pos..]]
      end

      private

      sig { returns(String) }
      attr_reader :cask_contents

      sig { returns(ProcessedSource) }
      attr_reader :processed_source

      sig { returns(BlockNode) }
      attr_reader :cask_block

      sig { returns(TreeRewriter) }
      attr_reader :tree_rewriter
    end

    require_relative "ast/release"
    require_relative "ast/stanzas"
    require_relative "ast/macos"
  end
end
