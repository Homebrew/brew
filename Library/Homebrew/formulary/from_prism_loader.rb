# typed: strict
# frozen_string_literal: true

require "formulary"
require "formula"
require "ruby_metadata"

module Formulary
  # Preserve the normal formula class, namespace and installation identity without evaluating its source.
  class FromPrismLoader < FormulaContentsLoader
    # An unrelated dynamic declaration must not hide literal flags during argument parsing.
    # Never cache a partial formula or infer options from conditional declarations.
    sig { params(loader: FormulaLoader).returns(T.nilable([String, Options])) }
    def self.literal_options(loader)
      if loader.is_a?(FromBottleLoader)
        return unless (source = loader.ruby_source)
      else
        path = loader.path
        return if path.extname != ".rb" || !path.file?

        Homebrew::Trust.require_trusted_formula!(loader.name, path)
        source = path.read
      end
      node = Homebrew::RubyMetadata.formula_class(source)
      return if node.constant_path.slice != Formulary.class_s(loader.name)

      body = node.body
      return unless body.is_a?(Prism::StatementsNode)

      [loader.name, declared_options(body)]
    rescue ArgumentError
      nil
    end

    sig { params(body: Prism::StatementsNode).returns(Options) }
    private_class_method def self.declared_options(body)
      spec = SoftwareSpec.new
      body.body.grep(Prism::CallNode).each do |call|
        next if call.receiver || call.block

        args = call.arguments&.arguments.to_a
        case call.name
        when :option
          name, description = args
          next if args.length > 2 || !name.is_a?(Prism::StringNode)
          next if description && !description.is_a?(Prism::StringNode)

          spec.option(name.unescaped, description&.unescaped.to_s)
        when :depends_on
          next unless args.one?

          dependency = Homebrew::RubyMetadata.literal(args.fetch(0))
          spec.depends_on(dependency) if dependency.is_a?(Hash)
        end
      rescue ArgumentError
        # A computed dependency must not hide the other declarations.
        next
      end
      spec.options
    end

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
