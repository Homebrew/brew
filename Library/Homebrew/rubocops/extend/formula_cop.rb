# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    # Abstract base class for all formula cops.
    class FormulaCop < Base
      extend T::Helpers
      include RangeHelp
      include HelperFunctions

      abstract!
      exclude_from_registry

      sig { returns(T.nilable(String)) }
      attr_accessor :file_path

      @registry = T.let(Registry.global, RuboCop::Cop::Registry)

      class FormulaNodes < T::Struct
        prop :node, RuboCop::AST::ClassNode
        prop :class_node, RuboCop::AST::ConstNode
        prop :parent_class_node, RuboCop::AST::ConstNode
        prop :body_node, T.nilable(RuboCop::AST::Node)
      end

      # This method is called by RuboCop and is the main entry point.
      sig { params(node: RuboCop::AST::ClassNode).void }
      def on_class(node)
        @file_path = T.let(processed_source.file_path, T.nilable(String))
        return unless file_path_allowed?
        return unless formula_class?(node)

        @body = T.let(node.body, T.nilable(RuboCop::AST::Node))

        formula_name = Pathname.new(@file_path).basename(".rb").to_s
        @formula_name = T.let(formula_name, T.nilable(String))
        audit_formula(FormulaNodes.new(node:, class_node: node.identifier, parent_class_node: node.parent_class,
                                       body_node: node.body))
      end

      sig { abstract.params(formula_nodes: FormulaNodes).void }
      def audit_formula(formula_nodes); end

      # Yields to block when there is a match.
      #
      # @param urls [Array] url/mirror method call nodes
      # @param regex [Regexp] pattern to match URLs
      sig {
        params(
          urls: T::Array[RuboCop::AST::Node], regex: Regexp,
          _block: T.proc.params(arg0: MatchData, arg1: String, arg2: Integer).void
        ).void
      }
      def audit_urls(urls, regex, &_block)
        urls.each_with_index do |url_node, index|
          url_string_node = parameters(url_node).fetch(0)
          url_string = string_content(url_string_node)
          match_object = regex_match_group(url_string_node, regex)
          next unless match_object

          offending_node(url_string_node.parent)
          yield match_object, url_string, index
        end
      end

      # Return all the caveats' string nodes in an array.
      sig { returns(T::Array[RuboCop::AST::Node]) }
      def caveats_strings
        return [] if @body.nil?

        find_strings(find_method_def(@body, :caveats)).to_a
      end

      # Returns the sha256 str node given a sha256 call node.
      sig { params(call: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
      def get_checksum_node(call)
        return if parameters(call).empty? || parameters(call).nil?

        if parameters(call).fetch(0).str_type?
          parameters(call).first
        # sha256 is passed as a key-value pair in bottle blocks
        elsif parameters(call).fetch(0).hash_type?
          hash_node = parameters(call).fetch(0)
          hash_node = T.cast(hash_node, RuboCop::AST::HashNode)
          if hash_node.keys.first.value == :cellar
            # sha256 :cellar :any, :tag "hexdigest"
            hash_node.values.last
          elsif hash_node.keys.first.is_a?(RuboCop::AST::SymbolNode)
            # sha256 :tag "hexdigest"
            hash_node.values.first
          else
            # Legacy bottle block syntax
            # sha256 "hexdigest" => :tag
            hash_node.keys.first
          end
        end
      end

      # Yields to a block with comment text as parameter.
      sig { params(_block: T.proc.params(arg0: String).void).void }
      def audit_comments(&_block)
        processed_source.comments.each do |comment_node|
          @offensive_node = comment_node
          yield comment_node.text
        end
      end

      # The name of the formula being audited.
      sig { returns(String) }
      def formula_name
        @formula_name || raise("`formula_name` is only available inside `audit_formula`")
      end

      # Returns true if the formula is versioned.
      sig { returns(T::Boolean) }
      def versioned_formula?
        return false if @formula_name.nil?

        @formula_name.include?("@")
      end

      private

      sig { params(node: RuboCop::AST::ClassNode).returns(T::Boolean) }
      def formula_class?(node)
        parent_class_node = node.parent_class
        class_names = %w[
          Formula
          GithubGistFormula
          ScriptFileFormula
          AmazonWebServicesFormula
        ]

        !!(parent_class_node && class_names.include?(string_content(parent_class_node)))
      end

      sig { returns(T::Array[Symbol]) }
      def on_system_methods
        return @on_system_methods if @on_system_methods

        on_system_methods = [:intel, :arm, :macos, :linux, :system, *MacOSVersion::SYMBOLS.keys].map do |m|
          :"on_#{m}"
        end
        @on_system_methods = T.let(on_system_methods, T.nilable(T::Array[Symbol]))
        on_system_methods
      end
    end

    require_relative "formula_cop/dependencies"
    require_relative "formula_cop/exceptions"
  end
end
