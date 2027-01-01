# typed: strict
# frozen_string_literal: true

require "ruby_metadata"

module Homebrew
  module Vulns
    # Proves independence of the metadata read by Match, not of installation.
    # Unknown Ruby or DSL is deliberately evaluated separately on each platform.
    module PlatformIndependence
      allowed_calls = {
        formula:  RubyMetadata::FORMULA_CALLS,
        source:   RubyMetadata::SOURCE_CALLS + [:depends_on, :uses_from_macos, :option],
        resource: RubyMetadata::SOURCE_CALLS,
        patch:    RubyMetadata::SOURCE_CALLS + [:resolves, :apply],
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
        definition = RubyMetadata.formula_class(source)
        body?(definition.body, :formula)
      rescue ArgumentError
        false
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
        return true if context == :formula && RubyMetadata.install_helpers?(node)

        arguments.each { |argument| RubyMetadata.literal(argument) }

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

      private_class_method :body?, :block_context
    end
  end
end
