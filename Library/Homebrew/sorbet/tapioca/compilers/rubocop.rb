# typed: strict
# frozen_string_literal: true

require_relative "../extensions/node_pattern"
require_relative "../node_pattern_types"
require "rubocop"
require_relative "../../../rubocops"

module Tapioca
  module Compilers
    # Generates signatures for the methods that RuboCop defines from node patterns.
    #
    # @see https://www.rubydoc.info/gems/rubocop-ast/RuboCop/AST/NodePattern/Macros
    # @see https://github.com/rubocop/rubocop-ast/blob/HEAD/lib/rubocop/ast/node_pattern/method_definer.rb
    class RuboCop < Tapioca::Dsl::Compiler
      extend T::Generic

      ConstantType = type_member { { fixed: T::Module[T.anything] } }

      sig { override.returns(T::Enumerable[T::Module[T.anything]]) }
      def self.gather_constants
        (Extensions::NodePattern.matchers.keys | Extensions::NodePattern.searches.keys).select do |mod|
          next false if (name = mod.name).nil?

          # exclude vendored code, to avoid contradicting their RBI files
          Object.const_source_location(name)&.first&.exclude?("/vendor/bundle/ruby/")
        end
      end

      sig { override.void }
      def decorate
        root.create_path(constant) do |klass|
          Extensions::NodePattern.matchers.fetch(constant, {}).each do |name, (pattern, defaults)|
            types = Homebrew::Tapioca::NodePatternTypes.new(pattern)
            captures = types.captures
            return_type = captures.empty? ? "TrueClass" : tuple_or_type(captures)
            create_pattern_method(
              klass, name, types, defaults,
              return_type:           as_nilable_type(return_type),
              yielded:               captures,
              block_result:          "returns(T.type_parameter(:U))",
              return_type_for_block: "T.nilable(T.type_parameter(:U))"
            )
          end

          Extensions::NodePattern.searches.fetch(constant, {}).each do |name, (pattern, defaults)|
            types = Homebrew::Tapioca::NodePatternTypes.new(pattern)
            if name.end_with?("?")
              create_pattern_method(klass, name, types, defaults, return_type: "T.nilable(TrueClass)")
            else
              yielded = types.captures.presence || [types.match]
              return_type = "T::Enumerator[#{tuple_or_type(yielded)}]"
              create_pattern_method(klass, name, types, defaults, return_type:, yielded:)
            end
          end
        end
      end

      private

      sig { params(types: T::Array[T::Types::Base]).returns(String) }
      def tuple_or_type(types)
        names = types.map(&:name).join(", ")
        types.one? ? names : "[#{names}]"
      end

      # Adds an overload that takes a block if given the types that are yielded to it, which may be none.
      sig {
        params(
          klass: RBI::Scope, name: Symbol, types: Homebrew::Tapioca::NodePatternTypes, defaults: T::Array[Symbol],
          return_type: String, yielded: T.nilable(T::Array[T::Types::Base]), block_result: String,
          return_type_for_block: String
        ).void
      }
      def create_pattern_method(klass, name, types, defaults, return_type:, yielded: nil, block_result: "void",
                                return_type_for_block: "void")
        positional, named = types.parameters.partition { |key, _| key.is_a?(Integer) }
        optional, required = named.sort.partition { |key, _| defaults.include?(key.to_s.to_sym) }
        parameters = [
          create_param("node", type: "::RuboCop::AST::Node"),
          *positional.sort.map { |index, type| create_param("param#{index}", type: type.name) },
          *required.map { |keyword, type| create_kw_param(keyword.to_s, type: type.name) },
          *optional.map do |keyword, type|
            create_kw_opt_param(keyword.to_s, type: type.name, default: "T.unsafe(nil)")
          end,
        ]

        klass.create_method(name.to_s, parameters:, return_type:) do |method|
          # RuboCop does not pass a block on to matchers and searches that have defaults.
          next if yielded.nil? || defaults.any?

          block_params = yielded.each_with_index.map { |type, index| "arg#{index}: #{type.name}" }.join(", ")
          block_type = ["T.proc", ("params(#{block_params})" if yielded.any?), block_result].compact.join(".")
          method.add_block_param("block")
          method.add_sig(
            type_params: extract_type_parameters([return_type_for_block]),
            params:      [*parameters.map(&:to_sig_param), RBI::SigParam.new("block", block_type)],
            return_type: return_type_for_block,
          )
        end
      end
    end
  end
end
