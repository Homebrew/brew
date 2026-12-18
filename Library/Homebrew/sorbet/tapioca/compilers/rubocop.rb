# typed: strict
# frozen_string_literal: true

require "rubocop"
require_relative "../../../rubocops"

module Tapioca
  module Compilers
    class RuboCop < Tapioca::Dsl::Compiler
      extend T::Generic

      # This should be a module whose singleton class contains RuboCop::AST::NodePattern::Macros,
      #   but I don't know how to express that in Sorbet.
      ConstantType = type_member { { fixed: T::Module[T.anything] } }
      sig { override.returns(T::Enumerable[T::Module[T.anything]]) }
      def self.gather_constants
        all_modules.select do |klass|
          next unless klass.singleton_class < ::RuboCop::AST::NodePattern::Macros

          name = klass.name
          next if name.nil?

          source_location = Object.const_source_location(name)
          next if source_location.nil?

          path = source_location.fetch(0).to_s
          # exclude vendored code, to avoid contradicting their RBI files
          !path.include?("/vendor/bundle/ruby/") &&
            # exclude source code that already has an RBI file
            !File.exist?("#{path}i") &&
            # exclude source code that doesn't use the DSLs
            File.readlines(path).any?(/def_node_/)
        end
      end

      sig { override.void }
      def decorate
        root.create_path(constant) do |klass|
          constant.instance_methods(false).each do |method_name|
            dsl_method = constant.instance_method(method_name)
            source_location = dsl_method.source_location
            next if source_location.nil?

            source_file, source_line = source_location
            source = File.readlines(source_file).fetch(source_line - 1).lstrip
            # For more info on these DSLs:
            #   https://www.rubydoc.info/gems/rubocop-ast/RuboCop/AST/NodePattern/Macros
            #   https://github.com/rubocop/rubocop-ast/blob/HEAD/lib/rubocop/ast/node_pattern.rb
            #   https://github.com/rubocop/rubocop-ast/blob/HEAD/lib/rubocop/ast/node_pattern/method_definer.rb
            # The type signatures below could maybe be stronger, but I only wanted to avoid errors:
            case source
            when /\Adef_node_matcher/
              # https://github.com/Shopify/tapioca/blob/3341a9b/lib/tapioca/rbi_ext/model.rb#L89
              klass.create_method(
                method_name.to_s,
                parameters:  [
                  create_param("node", type: "RuboCop::AST::Node"),
                  # The node defaults to `self`, so a required parameter is a positional `%1` in the pattern.
                  if dsl_method.parameters.any? { |type, _| type == :req }
                    create_rest_param("pattern", type: "T.any(String, Symbol)")
                  end,
                  create_kw_rest_param("kwargs", type: "T.untyped"),
                  create_block_param("block", type: "T.untyped"),
                ].compact,
                return_type: "T.untyped",
              )
            when /\Adef_node_search/
              klass.create_method(
                method_name.to_s,
                parameters:  [
                  create_param("node", type: "RuboCop::AST::Node"),
                  create_rest_param("pattern", type: "T.any(String, Symbol)"),
                  create_kw_rest_param("kwargs", type: "T.untyped"),
                  create_block_param("block", type: "T.untyped"),
                ],
                return_type: method_name.to_s.end_with?("?") ? "T::Boolean" : "T.untyped",
              )
            end
          end
        end
      end
    end
  end
end
