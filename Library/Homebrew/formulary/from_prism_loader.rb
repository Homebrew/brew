# typed: strict
# frozen_string_literal: true

require "formulary"
require "formula"
require "ruby_metadata"

module Formulary
  # Preserve the normal formula class, namespace and installation identity without evaluating its source.
  class FromPrismLoader < FormulaContentsLoader
    # The migrator must also check for declarations the metadata reader omits.
    sig { returns(Prism::ClassNode) }
    def definition
      @definition ||= T.let(Homebrew::RubyMetadata.formula_class(contents), T.nilable(Prism::ClassNode))
    end

    sig { override.params(flags: T::Array[String], ignore_errors: T::Boolean).returns(T.class_of(Formula)) }
    def klass(flags:, ignore_errors:)
      Homebrew::Trust.require_trusted_formula!(name, path)

      node = definition
      class_name = Formulary.class_s(name)
      raise ArgumentError, "Expected metadata for #{class_name}" if node.constant_path.slice != class_name

      namespace = :"FormulaNamespace#{Formulary.namespace_key("#{path}:#{contents}")}Metadata"
      mod = Formulary.replace_namespace(namespace)
      mod.const_set(:BUILD_FLAGS, flags)
      mod.const_set(:LOADED_FROM_METADATA, true) if @from_metadata
      klass = Class.new(Formula)
      mod.const_set(class_name, klass)
      # Formula.inherited ran before the anonymous class could see its namespace's BUILD_FLAGS.
      klass.initialize_software_specs(flags) if flags.present?
      klass.define_method(:install) { raise NotImplementedError, "Cannot install from metadata" }
      Homebrew::RubyMetadata.read(klass, node.body, :formula)
      klass
    rescue NameError, ArgumentError, ScriptError, MethodDeprecatedError, MacOSVersion::Error => e
      Formulary.remove_namespace(namespace) if namespace
      raise FormulaUnreadableError.new(name, e)
    end
  end
end
