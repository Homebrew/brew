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
      formula:    FORMULA_CALLS + [
        :compatibility_version, :no_autobump!, :allow_network_access!, :deny_network_access!,
        :link_overwrite, :skip_clean, :preserve_rpath, :fails_with, :needs, :patch, :pour_bottle?
      ],
      fails_with: [:version, :build, :cause],
      bottle:     [:root_url, :manifest_sha256, :sha256, :rebuild],
      source:     SOURCE_CALLS + [:depends_on, :uses_from_macos, :option, :patch, :fails_with],
      resource:   SOURCE_CALLS + [:patch],
      patch:      SOURCE_CALLS + [:apply, :resolves, :type, :directory, :file],
      cask:       [:arch, :os, :version, :sha256, :url, :name, :desc, :homepage, :auto_updates, :container,
                   :depends_on, :conflicts_with, :caveats, :no_autobump!, :deprecate!, :disable!, :rename,
                   *::Cask::DSL::ARTIFACT_DSL_METHODS],
    }
    CALLS = T.let(calls.freeze, T::Hash[Symbol, T::Array[Symbol]])
    dsl_blocks = {
      resource:   [:formula, :source],
      patch:      [:formula, :source, :resource],
      fails_with: [:formula, :source],
    }
    DSL_BLOCKS = T.let(dsl_blocks.freeze, T::Hash[Symbol, T::Array[Symbol]])
    private_constant :CALLS, :DSL_BLOCKS

    # Require the whole file to be one definition. Never use Prism's error recovery to load a package.
    sig { params(source: String).returns(Prism::Node) }
    private_class_method def self.definition(source)
      parsed = Prism.parse(source)
      nodes = parsed.value.statements.body
      raise ArgumentError, "Invalid Ruby metadata" if !parsed.success? || !nodes.one?

      nodes.fetch(0)
    end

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
    private_class_method def self.unsupported(node)
      detail = node.is_a?(Prism::CallNode) ? node.name : node.type
      raise ArgumentError, "Unsupported Ruby metadata at line #{node.location.start_line} (#{detail})"
    end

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
        # Prism can also represent multiline heredocs as a sequence of literal parts.
        node.parts.map { |part| substitution(part, cask) }.join
      else
        unsupported(node)
      end
    end

    sig { params(part: Prism::Node, cask: T.nilable(::Cask::DSL)).returns(String) }
    private_class_method def self.substitution(part, cask)
      return part.unescaped if part.is_a?(Prism::StringNode)

      unsupported(part) if !cask || !part.is_a?(Prism::EmbeddedStatementsNode)

      # Match the entire interpolation. No Ruby expressions or method names from the input are dispatched.
      case (expression = part.statements&.slice)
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

    ChecksumTables = T.type_alias { T::Hash[Symbol, T::Hash[String, String]] }
    private_constant :ChecksumTables

    sig { params(target: Object, body: T.nilable(Prism::Node), context: Symbol, tables: ChecksumTables).void }
    def self.read(target, body, context, tables: {})
      return if body.nil?

      unsupported(body) unless body.is_a?(Prism::StatementsNode)

      body.body.each do |node|
        case node
        when Prism::LocalVariableWriteNode
          unsupported(node) if context != :resource

          tables[node.name] = checksum_table(node)
        when Prism::DefNode
          unsupported(node) if context != :formula

          read_method(target, node)
        when Prism::IfNode
          unsupported(node) if [:formula, :source, :resource].exclude?(context)
          read(target, selected_branch(node), context, tables:)
        when Prism::CallNode
          unsupported(node) if node.receiver
          next if context == :formula && (node.slice == "private" || install_helpers?(node))

          call(target, node, context, tables)
        else unsupported(node)
        end
      end
    end

    sig { params(node: Prism::LocalVariableWriteNode).returns(T::Hash[String, String]) }
    private_class_method def self.checksum_table(node)
      table = literal(node.value)
      unsupported(node) if !table.is_a?(Hash) || !table.all? { |k, v| k.is_a?(String) && v.is_a?(String) }

      table
    end

    # Keep the presence of action hooks. Helpers are inert unless they override Formula behaviour.
    sig { params(target: Object, node: Prism::DefNode).void }
    private_class_method def self.read_method(target, node)
      unsupported(node) if node.receiver || !target.is_a?(Class)
      case node.name
      when :install, :caveats, :python3
        unsupported(node) if node.parameters
        target.mark_unavailable("caveats") if node.name == :caveats && target < Formula
      when :fetch, :post_install
        unsupported(node) if node.parameters
        target.define_method(node.name) { raise NotImplementedError, "Cannot run actions from metadata" }
      else
        unsupported(node) if target.method_defined?(node.name) || target.private_method_defined?(node.name)
      end
    end

    sig { params(node: Prism::IfNode).returns(T.nilable(Prism::StatementsNode)) }
    private_class_method def self.selected_branch(node)
      matches = case node.predicate.slice
      when "Hardware::CPU.arm?" then OnSystem.arch_condition_met?(:arm)
      when "Hardware::CPU.intel?" then OnSystem.arch_condition_met?(:intel)
      else clang_condition?(node.predicate)
      end
      return node.statements if matches

      case (alternative = node.subsequent)
      when Prism::IfNode then selected_branch(alternative)
      when Prism::ElseNode then alternative.statements
      end
    end

    # Only compare Homebrew's own compiler version with a literal build number.
    sig { params(predicate: Prism::Node).returns(T::Boolean) }
    private_class_method def self.clang_condition?(predicate)
      unsupported(predicate) if !predicate.is_a?(Prism::CallNode) || predicate.block
      unsupported(predicate) if predicate.receiver&.slice != "DevelopmentTools.clang_build_version"

      args = predicate.arguments&.arguments || []
      build = args.first
      unsupported(predicate) if !args.one? || !build.is_a?(Prism::IntegerNode)

      version = DevelopmentTools.clang_build_version
      case predicate.name
      when :<= then version <= build.value
      when :>= then version >= build.value
      when :== then version == build.value
      when :< then version < build.value
      else unsupported(predicate)
      end
    end

    # These mixins provide install helpers without an included hook.
    sig { params(node: Prism::CallNode).returns(T::Boolean) }
    def self.install_helpers?(node)
      return false if node.name != :include || node.block

      %w[Language::Python::Virtualenv Language::Python::Shebang Language::Perl::Shebang].include?(node.arguments&.slice)
    end

    # A bootstrap resource can select a literal checksum and use its own version in the URL.
    sig {
      params(target: Object, name: Symbol, arg: Prism::Node, tables: ChecksumTables, cask: T.nilable(::Cask::DSL))
        .returns(T.nilable(Object))
    }
    private_class_method def self.argument(target, name, arg, tables, cask:)
      return literal(arg, cask:) unless target.is_a?(Resource)

      if name == :sha256 && arg.is_a?(Prism::CallNode) && arg.name == :[] && !arg.block
        return resource_checksum(arg, tables)
      end
      return literal(arg) if name != :url || !arg.is_a?(Prism::InterpolatedStringNode)

      arg.parts.map do |part|
        next part.unescaped if part.is_a?(Prism::StringNode)

        unsupported(part) if !part.is_a?(Prism::EmbeddedStatementsNode) || part.statements&.slice != "version"

        (target.version || unsupported(part)).to_s
      end.join
    end

    sig { params(arg: Prism::CallNode, tables: ChecksumTables).returns(String) }
    private_class_method def self.resource_checksum(arg, tables)
      receiver = arg.receiver
      keys = arg.arguments&.arguments || []
      key = keys.first
      unsupported(arg) if !receiver.is_a?(Prism::LocalVariableReadNode) || !keys.one? || !key.is_a?(Prism::StringNode)

      tables.dig(receiver.name, key.unescaped) || unsupported(arg)
    end

    sig { params(target: Object, node: Prism::CallNode, context: Symbol, tables: ChecksumTables).void }
    private_class_method def self.call(target, node, context, tables)
      name = node.name
      args = node.arguments&.arguments.to_a.dup

      cask = target if target.is_a?(::Cask::DSL)
      keywords = args.pop if args.last.is_a?(Prism::KeywordHashNode)
      kwargs = keywords ? literal(keywords, cask:) : {}
      unsupported(node) unless kwargs.is_a?(Hash)

      values = args.map { |arg| argument(target, name, arg, tables, cask:) }
      block = node.block
      unless block
        unsupported(node) unless CALLS.fetch(context).include?(name)

        target.public_send(name, *values, **kwargs)
        return
      end

      unsupported(node) if !block.is_a?(Prism::BlockNode) || block.parameters

      if OnSystem::BLOCK_NAMES.include?(name) && context != :bottle
        target.public_send(name, *values, **kwargs) { read(target, block.body, context, tables:) }
      elsif DSL_BLOCKS.fetch(name, []).include?(context)
        target.public_send(name, *values, **kwargs) { Homebrew::RubyMetadata.read(self, block.body, name) }
      else
        read_block(target, node, block, context)
      end
    end

    sig { params(target: Object, node: Prism::CallNode, block: Prism::BlockNode, context: Symbol).void }
    private_class_method def self.read_block(target, node, block, context)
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
  end
end
