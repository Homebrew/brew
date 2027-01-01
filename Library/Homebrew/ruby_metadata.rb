# typed: strict
# frozen_string_literal: true

require "prism"
require "cask/dsl"
require "on_system"

module Homebrew
  # Read the declarative subset of a single Ruby package without loading its code.
  module RubyMetadata
    SOURCE_CALLS = [:url, :mirror, :version, :sha256, :sha1, :md5].freeze
    formula_calls = (SOURCE_CALLS + [
      :desc, :homepage, :head, :revision, :version_scheme, :license, :depends_on,
      :uses_from_macos, :keg_only, :conflicts_with, :option, :deprecated_option,
      :deprecate!, :disable!, :pypi_packages
    ])
    FORMULA_CALLS = T.let(formula_calls.freeze, T::Array[Symbol])
    calls = {
      formula:  FORMULA_CALLS + [:compatibility_version, :no_autobump!, :allow_network_access!, :deny_network_access!,
                                 :link_overwrite, :skip_clean, :preserve_rpath, :fails_with, :needs, :patch],
      bottle:   [:root_url, :manifest_sha256, :sha256, :rebuild],
      source:   SOURCE_CALLS + [:depends_on, :uses_from_macos, :option, :patch],
      resource: SOURCE_CALLS + [:patch],
      patch:    SOURCE_CALLS + [:apply, :resolves, :type, :directory, :file],
      cask:     [:arch, :os, :version, :sha256, :url, :name, :desc, :homepage, :auto_updates, :container,
                 :depends_on, :conflicts_with, :caveats, :no_autobump!, :deprecate!, :disable!, :rename,
                 *::Cask::DSL::ARTIFACT_DSL_METHODS],
    }
    CALLS = T.let(calls.freeze, T::Hash[Symbol, T::Array[Symbol]])
    resource_blocks = { resource: [:formula, :source], patch: [:formula, :source, :resource] }
    RESOURCE_BLOCKS = T.let(resource_blocks.freeze, T::Hash[Symbol, T::Array[Symbol]])
    private_constant :CALLS, :RESOURCE_BLOCKS

    # Require the whole file to be one definition. Never use Prism's error recovery to load a package.
    sig { params(source: String).returns(Prism::Node) }
    def self.definition(source)
      parsed = Prism.parse(source)
      nodes = parsed.value.statements.body
      raise ArgumentError, "Invalid Ruby metadata" if !parsed.success? || !nodes.one?

      nodes.fetch(0)
    end
    private_class_method :definition

    sig { params(source: String).returns(Prism::ClassNode) }
    def self.formula_class(source)
      node = definition(source)
      if !node.is_a?(Prism::ClassNode) || !node.constant_path.is_a?(Prism::ConstantReadNode)
        raise ArgumentError, "Expected a single formula class for metadata"
      end

      parent = node.superclass
      if !parent.is_a?(Prism::ConstantReadNode) || parent.name != :Formula
        raise ArgumentError, "Expected Formula metadata"
      end

      node
    end

    sig { params(source: String).returns([String, T.nilable(Prism::Node)]) }
    def self.cask(source)
      node = definition(source)
      if !node.is_a?(Prism::CallNode) || node.receiver || node.name != :cask
        raise ArgumentError, "Expected a single cask for metadata"
      end

      args = node.arguments&.arguments || []
      token = args.first
      block = node.block
      if !args.one? || !token.is_a?(Prism::StringNode) || !block.is_a?(Prism::BlockNode) || block.parameters
        raise ArgumentError, "Expected a literal cask token and metadata block"
      end

      [token.unescaped, block.body]
    end

    sig { params(node: Prism::Node).returns(T.noreturn) }
    def self.unsupported(node)
      detail = node.is_a?(Prism::CallNode) ? node.name : node.type
      raise ArgumentError, "Unsupported Ruby metadata at line #{node.location.start_line} (#{detail})"
    end
    private_class_method :unsupported

    sig { params(node: Prism::Node, cask: T.nilable(::Cask::DSL)).returns(T.nilable(Object)) }
    def self.literal(node, cask: nil)
      case node
      when Prism::StringNode then node.unescaped
      when Prism::SymbolNode then node.unescaped.to_sym
      when Prism::IntegerNode, Prism::FloatNode then node.value
      when Prism::TrueNode then true
      when Prism::FalseNode then false
      when Prism::NilNode then nil
      when Prism::ArrayNode
        node.elements.map { |element| literal(element, cask:) }
      when Prism::HashNode, Prism::KeywordHashNode
        node.elements.to_h do |item|
          unsupported(item) unless item.is_a?(Prism::AssocNode)

          [literal(item.key, cask:), literal(item.value, cask:)]
        end
      when Prism::InterpolatedStringNode
        unsupported(node) unless cask

        node.parts.map { |part| substitution(part, cask) }.join
      else
        unsupported(node)
      end
    end

    sig { params(part: Prism::Node, cask: ::Cask::DSL).returns(String) }
    def self.substitution(part, cask)
      return part.unescaped if part.is_a?(Prism::StringNode)

      unsupported(part) unless part.is_a?(Prism::EmbeddedStatementsNode)

      # Match the entire interpolation. No Ruby expressions or method names from the input are dispatched.
      expression = part.statements&.slice
      case expression
      when "arch" then return cask.arch.to_s
      when "os" then return cask.os.to_s
      when "appdir" then return cask.appdir.to_s
      end

      version = cask.version || unsupported(part)
      case expression
      when "version" then version.to_s
      when "version.major" then version.major.to_s
      when "version.minor" then version.minor.to_s
      when "version.major_minor" then version.major_minor.to_s
      when "version.major_minor_patch" then version.major_minor_patch.to_s
      when "version.dots_to_underscores" then version.tr(".", "_")
      when "version.dots_to_hyphens" then version.tr(".", "-")
      when "version.no_dots" then version.delete(".")
      when "version.csv.first" then version.csv.first.to_s
      when "version.csv.second" then version.csv.second.to_s
      when "version.csv.third" then version.csv.third.to_s
      else unsupported(part)
      end
    end
    private_class_method :substitution

    sig { params(target: Object, body: T.nilable(Prism::Node), context: Symbol).void }
    def self.read(target, body, context)
      return if body.nil?

      unsupported(body) unless body.is_a?(Prism::StatementsNode)

      body.body.each do |node|
        if target.is_a?(Class) && node.is_a?(Prism::DefNode)
          unsupported(node) if node.receiver || node.parameters
          case node.name
          when :install, :caveats
            target.mark_unavailable("caveats") if node.name == :caveats && target.is_a?(Fields)
            next
          when :fetch, :post_install
            target.define_method(node.name) { raise NotImplementedError, "Cannot run actions from metadata" }
            next
          else unsupported(node)
          end
        end
        unsupported(node) if !node.is_a?(Prism::CallNode) || node.receiver

        next if context == :formula && virtualenv?(node)

        call(target, node, context)
      end
    end

    # This mixin only provides install helpers and has no included hook.
    sig { params(node: Prism::CallNode).returns(T::Boolean) }
    def self.virtualenv?(node)
      args = node.arguments&.arguments || []
      node.name == :include && !node.block && args.one? && args.first&.slice == "Language::Python::Virtualenv"
    end

    sig { params(target: Object, node: Prism::CallNode, context: Symbol).void }
    def self.call(target, node, context)
      name = node.name
      args = node.arguments&.arguments.to_a.dup

      cask = target if target.is_a?(::Cask::DSL)
      keywords = args.pop if args.last.is_a?(Prism::KeywordHashNode)
      kwargs = keywords ? literal(keywords, cask:) : {}
      unsupported(node) unless kwargs.is_a?(Hash)

      values = args.map { |arg| literal(arg, cask:) }
      block = node.block
      unless block
        unsupported(node) unless CALLS.fetch(context).include?(name)

        target.public_send(name, *values, **kwargs)
        return
      end

      unsupported(node) if !block.is_a?(Prism::BlockNode) || block.parameters

      if OnSystem::BLOCK_NAMES.include?(name) && context != :bottle
        target.public_send(name, *values, **kwargs) { read(target, block.body, context) }
      elsif RESOURCE_BLOCKS.fetch(name, []).include?(context)
        target.public_send(name, *values, **kwargs) { Homebrew::RubyMetadata.read(self, block.body, name) }
      else
        read_block(target, node, block, context)
      end
    end
    private_class_method :call

    sig { params(target: Object, node: Prism::CallNode, block: Prism::BlockNode, context: Symbol).void }
    def self.read_block(target, node, block, context)
      name = node.name
      unsupported(node) if node.arguments

      return if name == :livecheck && context == :resource
      if name == :livecheck && target.is_a?(Fields)
        return target.mark_unavailable("skip_livecheck", "autobump", "no_autobump_message")
      end

      if target.is_a?(::Cask::DSL)
        return target.mark_unavailable("caveats", "caveats_rosetta") if name == :caveats
        return if [:preflight, :postflight, :uninstall_preflight, :uninstall_postflight].include?(name)
        return if ::Cask::DSL::INSTALL_STEP_ARTIFACT_CLASSES.any? { it.dsl_key == name }

        unsupported(block)
      end
      unsupported(block) if context != :formula || !target.is_a?(Class) || !(target < Formula)

      case name
      when :bottle
        target.bottle { Homebrew::RubyMetadata.read(self, block.body, :bottle) }
      when :stable, :head
        target.public_send(name) { Homebrew::RubyMetadata.read(self, block.body, :source) }
      when :test
        target.test { raise NotImplementedError, "Cannot run tests from metadata" }
      when :service, :post_install_steps
        target.mark_unavailable(name.to_s)
      else
        unsupported(block)
      end
    end
    private_class_method :read_block
  end
end
