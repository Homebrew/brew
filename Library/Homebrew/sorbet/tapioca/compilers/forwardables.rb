# typed: strict
# frozen_string_literal: true

require_relative "../extensions/forwardable"
require_relative "../../../global"
require "cask/cask"
require "formula"
require "formula_pin"
require "sorbet/tapioca/utils"
require "utils/ast"

module Tapioca
  module Compilers
    # Generates signatures for the methods that `Forwardable` defines from those of the methods they delegate to.
    #
    # Sorbet infers `*args` and `&block` for `def_delegator` and `def_delegators`, which conflicts with
    # more precise parameters, so use `delegate` for methods that have signatures.
    class Forwardables < Tapioca::Dsl::Compiler
      extend T::Generic

      FORWARDABLE_FILENAME = "forwardable.rb"
      ARRAY_METHODS = ["to_a", "to_ary"].freeze
      HASH_METHODS = ["to_h", "to_hash"].freeze
      STRING_METHODS = ["to_s", "to_str", "to_json"].freeze
      # Use this to override the default return type of a forwarded method:
      RETURN_TYPE_OVERRIDES = T.let({
        "::Cask::Cask" => { "url" => "T.nilable(::Cask::URL)" },
        "::Formula"    => {
          # Every subclass has a `livecheck`.
          "livecheck" => "::Livecheck",
          # Formulae are not valid without a version.
          "version"   => "::Version",
        },
      }.freeze, T::Hash[String, T::Hash[String, String]])

      # The types of instance variables that are not `initialize` parameters:
      INSTANCE_VARIABLE_TYPES = T.let({
        "Cask::Cask"   => { "@dsl" => ::Cask::DSL },
        "Formula"      => { "@pin" => ::FormulaPin },
        "SoftwareSpec" => { "@resource" => ::Resource::Formula },
      }.freeze, T::Hash[String, T::Hash[String, T::Module[T.anything]]])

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
        targets = delegated_methods(class_method ? constant.singleton_class : constant, method.name)
        # Only use the signatures if every method that could be called has one that can be copied.
        targets = [] unless targets.all? { copyable_signature?(it) }
        return_types = targets.map { compile_method_return_type_to_rbi(it) }.uniq
        visibility = if method.owner.private_method_defined?(name, false)
          RBI::Private.new
        else
          RBI::Public.new
        end
        parameters = if targets.one?
          compile_method_parameters_to_rbi(targets.fetch(0))
        else
          [
            create_rest_param("args", type: "T.anything"),
            create_block_param("block", type: "T.untyped"),
          ]
        end
        klass.create_method(
          name,
          parameters:,
          return_type:  return_type(klass.to_s, name, return_types),
          class_method:,
          visibility:,
        )
      end

      # Returns the methods that may be called by a method, following any delegation.
      sig { params(mod: T::Module[T.anything], name: Symbol).returns(T::Array[UnboundMethod]) }
      def delegated_methods(mod, name)
        return [] if !mod.method_defined?(name) && !mod.private_method_defined?(name)

        method = mod.instance_method(name)
        accessor, delegated_name = Extensions::Forwardable.delegations.dig(method.owner, method.name)
        return [method] if accessor.nil? || delegated_name.nil?

        receivers = if accessor == "self.class"
          [mod.singleton_class]
        elsif (type = INSTANCE_VARIABLE_TYPES.dig(mod.name.to_s, accessor))
          [type]
        elsif accessor.start_with?("@")
          signature = signature_of(mod.instance_method(:initialize))
          modules_in(signature&.arg_types.to_h[accessor.delete_prefix("@").to_sym])
        else
          delegated_methods(mod, accessor.to_sym).flat_map { modules_in(signature_of(it)&.return_type) }
        end
        receivers.flat_map { |receiver| delegated_methods(receiver, delegated_name) }
      end

      # `T.self_type` would refer to the delegating class, and Tapioca swaps the types of `*args` and keywords.
      sig { params(method: UnboundMethod).returns(T::Boolean) }
      def copyable_signature?(method)
        signature = signature_of(method)
        return false if signature.nil? || signature.return_type.to_s.include?("T.self_type")

        signature.rest_name.nil? || signature.kwarg_types.empty?
      end

      # Sorbet only applies the signature of e.g. `attr_reader :foo, :bar` to its first method.
      sig { params(method: T.any(Method, UnboundMethod)).returns(T.untyped) }
      def signature_of(method)
        signature = super
        return signature if signature

        owner = method.owner
        owner.instance_methods(false)
             .filter_map { super(owner.instance_method(it)) }
             .find { it.method.source_location == method.source_location }
      end

      sig { params(type: T.nilable(T::Types::Base)).returns(T::Array[T::Module[T.anything]]) }
      def modules_in(type)
        case type
        when T::Types::Union then type.types.flat_map { modules_in(it) } - [NilClass]
        when T::Types::Simple then [type.raw_type]
        else []
        end
      end

      sig { params(klass: String, name: String, types: T::Array[String]).returns(String) }
      def return_type(klass, name, types)
        if (override = RETURN_TYPE_OVERRIDES.dig(klass, name)) then override
        elsif types.any? then types.one? ? types.fetch(0) : "T.any(#{types.join(", ")})"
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
