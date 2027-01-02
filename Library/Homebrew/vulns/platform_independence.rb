# typed: strict
# frozen_string_literal: true

require "prism"

module Homebrew
  module Vulns
    # Proves independence of the metadata read by Match, not of installation.
    # Unknown Ruby or DSL is deliberately evaluated separately on each platform.
    module PlatformIndependence
      SOURCE_CALLS = [:url, :mirror, :version, :sha256, :sha1, :md5].freeze
      formula_calls = (SOURCE_CALLS + [
        :desc, :homepage, :head, :revision, :version_scheme, :license, :depends_on,
        :uses_from_macos, :keg_only, :conflicts_with, :option, :deprecated_option,
        :deprecate!, :disable!, :pypi_packages
      ])
      FORMULA_CALLS = T.let(formula_calls.freeze, T::Array[Symbol])

      allowed_calls = {
        formula:  FORMULA_CALLS,
        source:   SOURCE_CALLS + [:depends_on, :uses_from_macos, :option],
        resource: SOURCE_CALLS,
        patch:    SOURCE_CALLS + [:resolves, :apply],
        bottle:   [:sha256, :sha1, :root_url, :cellar, :prefix, :rebuild],
      }
      ALLOWED_CALLS = T.let(allowed_calls.freeze, T::Hash[Symbol, T::Array[Symbol]])
      private_constant :ALLOWED_CALLS

      sig { params(formula: Formula).returns(T::Boolean) }
      def self.formula?(formula)
        source?(Formulary.formula_contents(formula.path))
      rescue SystemCallError
        false
      end

      sig { params(source: String).returns(T::Boolean) }
      def self.source?(source)
        parsed = Prism.parse(source)
        return false unless parsed.success?

        statements = parsed.value.statements.body
        definition = statements.first
        return false if !statements.one? || !definition.is_a?(Prism::ClassNode)
        return false unless definition.constant_path.is_a?(Prism::ConstantReadNode)

        parent = definition.superclass
        return false if !parent.is_a?(Prism::ConstantReadNode) || parent.name != :Formula

        body?(definition.body, :formula)
      end

      sig { params(body: T.nilable(Prism::Node), context: Symbol).returns(T::Boolean) }
      def self.body?(body, context)
        return true if body.nil?
        return false unless body.is_a?(Prism::StatementsNode)

        body.body.all? do |node|
          # These methods and Formula.test's block are stored, never invoked by
          # loading or matching. No arbitrary helpers or metadata overrides.
          if context == :formula && node.is_a?(Prism::DefNode)
            next node.receiver.nil? && node.parameters.nil? && [:install, :post_install, :caveats].include?(node.name)
          end
          next false if !node.is_a?(Prism::CallNode) || !node.receiver.nil?

          allowed_call?(node, context)
        end
      end

      sig { params(node: Prism::CallNode, context: Symbol).returns(T::Boolean) }
      private_class_method def self.allowed_call?(node, context)
        arguments = node.arguments&.arguments || []
        block = node.block
        if context == :formula && node.name == :include && block.nil?
          # This mixin defines installation helpers only, with no included hook.
          return arguments.one? && arguments.fetch(0).location.slice == "Language::Python::Virtualenv"
        end
        return false unless arguments.all? { |argument| literal?(argument) }

        return ALLOWED_CALLS.fetch(context, []).include?(node.name) unless block

        allowed_block?(node, context, arguments)
      end

      sig { params(node: Prism::CallNode, context: Symbol, arguments: T::Array[Prism::Node]).returns(T::Boolean) }
      def self.allowed_block?(node, context, arguments)
        block = node.block
        return false if !block.is_a?(Prism::BlockNode) || !block.parameters.nil?
        return true if context == :formula && node.name == :test && arguments.empty?

        nested = block_context(node.name, context, arguments)
        return false unless nested

        body?(block.body, nested)
      end
      private_class_method :allowed_block?

      sig { params(name: Symbol, context: Symbol, arguments: T::Array[Prism::Node]).returns(T.nilable(Symbol)) }
      def self.block_context(name, context, arguments)
        case name
        when :stable, :head then :source if context == :formula && arguments.empty?
        when :bottle then :bottle if context == :formula && arguments.empty?
        when :resource
          :resource if [:formula, :source].include?(context) && arguments.one? &&
                       arguments.first.is_a?(Prism::StringNode)
        when :patch then :patch if [:formula, :source, :resource].include?(context)
        end
      end

      sig { params(node: Prism::Node).returns(T::Boolean) }
      def self.literal?(node)
        case node
        when Prism::StringNode, Prism::SymbolNode, Prism::IntegerNode, Prism::FloatNode,
             Prism::TrueNode, Prism::FalseNode, Prism::NilNode
          true
        when Prism::ArrayNode
          node.elements.all? { |element| literal?(element) }
        when Prism::HashNode, Prism::KeywordHashNode
          node.elements.all? do |element|
            element.is_a?(Prism::AssocNode) && literal?(element.key) && literal?(element.value)
          end
        else
          false
        end
      end
      private_class_method :body?, :block_context, :literal?
    end
  end
end
