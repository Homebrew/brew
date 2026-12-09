# typed: strict
# frozen_string_literal: true

require_relative "../../../global"
require "sorbet/tapioca/utils"
require "utils/ast"

module Tapioca
  module Compilers
    class Forwardables < Tapioca::Dsl::Compiler
      extend T::Generic

      FORWARDABLE_FILENAME = "forwardable.rb"
      ARRAY_METHODS = ["to_a", "to_ary"].freeze
      HASH_METHODS = ["to_h", "to_hash"].freeze
      STRING_METHODS = ["to_s", "to_str", "to_json"].freeze
      # Use this to override the default return type of a forwarded method:
      RETURN_TYPE_OVERRIDES = T.let({
        "::Cask::Cask" => {
          "on_system_block_min_os" => "T.nilable(MacOSVersion)",
          "url"                    => "T.nilable(::Cask::URL)",
        },
      }.freeze, T::Hash[String, T::Hash[String, String]])

      ConstantType = type_member { { fixed: T::Module[T.anything] } }

      sig { override.returns(T::Enumerable[T::Module[T.anything]]) }
      def self.gather_constants
        Homebrew::Tapioca::Utils.named_objects_with_module(Forwardable).reject do |obj|
          name = obj.name
          next false if name.nil?

          # Avoid duplicate stubs for forwardables that are defined in vendored gems
          Object.const_source_location(name)&.first&.include?("vendor/bundle/ruby")
        end
      end

      sig { override.void }
      def decorate
        root.create_path(constant) do |klass|
          Homebrew::Tapioca::Utils.methods_from_file(constant, FORWARDABLE_FILENAME)
                                  .each { |method| compile_forwardable_method(klass, method) }
          Homebrew::Tapioca::Utils.methods_from_file(constant, FORWARDABLE_FILENAME, class_methods: true)
                                  .each { |method| compile_forwardable_method(klass, method, class_method: true) }
        end
      end

      private

      sig { params(klass: RBI::Scope, method: T.any(Method, UnboundMethod), class_method: T::Boolean).void }
      def compile_forwardable_method(klass, method, class_method: false)
        name = method.name.to_s
        return_type = return_type(klass.to_s, name)
        visibility = if method.owner.private_method_defined?(name, false)
          RBI::Private.new
        else
          RBI::Public.new
        end
        klass.create_method(
          name,
          parameters:   [
            create_rest_param("args", type: "T.untyped"),
            create_block_param("block", type: "T.untyped"),
          ],
          return_type:,
          class_method:,
          visibility:,
        )
      end

      sig { params(klass: String, name: String).returns(String) }
      def return_type(klass, name)
        if (override = RETURN_TYPE_OVERRIDES.dig(klass, name)) then override
        elsif name.end_with?("?") then "T::Boolean"
        elsif ARRAY_METHODS.include?(name) then "Array"
        elsif HASH_METHODS.include?(name) then "Hash"
        elsif STRING_METHODS.include?(name) then "String"
        else
          "T.untyped"
        end
      end
    end
  end
end
