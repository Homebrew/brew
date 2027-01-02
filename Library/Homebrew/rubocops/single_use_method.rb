# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Checks for methods that are only called once and so can be inlined into their caller.
      #
      # Formula classes are self-contained, so only references in the same file are counted.
      # Elsewhere, only non-public methods are checked and the project index must contain no other
      # definition of or reference to the method name, including a symbol or symbol hash key.
      #
      # Any other mention of the method name in the file, e.g. a symbol passed to `send` or the
      # name inside a string, counts as a reference.
      #
      # Methods using `return`, `yield`, `super`, `on_*` blocks, memoisation or a block parameter are
      # skipped as they cannot be moved into their caller unchanged. So are methods with a `rescue` or
      # `ensure` called in a condition or rescuing into a variable name the caller already uses, and
      # methods whose enclosing methods or blocks would then exceed an enabled `Metrics` length,
      # ABC size, complexity or nesting limit.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # def install
      #   system "make", *make_args
      # end
      #
      # def make_args
      #   ["PREFIX=#{prefix}"]
      # end
      #
      # # good
      # def install
      #   system "make", "PREFIX=#{prefix}"
      # end
      # ```
      class SingleUseMethod < Base
        include ProjectIndexHelp

        MSG = "Inline `%<method>s` into its only caller."
        IDENTIFIER_PATTERN = /[a-zA-Z_]\w*[?!=]?/
        NAME_PREFIX_PATTERN = /[a-zA-Z_]\w*\z/
        # A symbol, e.g. `receive(:name)`, or a symbol hash key, e.g. `receive_messages(name: value)`.
        SYMBOL_PATTERN = /(?<![:\w]):"?([a-zA-Z_]\w*[?!=]?)|(?<![:\w])([a-zA-Z_]\w*[?!]?):(?!:)/
        # Homebrew also calls these formula methods by name, so they must stay methods.
        FORMULA_HOOK_METHODS = [:caveats, :fetch, :install, :post_install, :test].freeze

        METHOD_METRICS = %w[
          Metrics/MethodLength Metrics/AbcSize Metrics/CyclomaticComplexity Metrics/PerceivedComplexity
        ].freeze

        # Expose RuboCop's own complexity scoring so inlining is checked against the same limits.
        # These methods are inherited, so there are no definitions to move into a `public` section.
        # rubocop:disable Style/AccessModifierDeclarations
        class CyclomaticComplexityScore < Metrics::CyclomaticComplexity
          exclude_from_registry
          public :complexity, :reset_repeated_csend
        end

        class PerceivedComplexityScore < Metrics::PerceivedComplexity
          exclude_from_registry
          public :complexity, :reset_repeated_csend
        end

        class BlockNestingScore < Metrics::BlockNesting
          exclude_from_registry
          public :consider_node?, :count_if_block?

          # Read e.g. `CountModifierForms` from `Metrics/BlockNesting` rather than this class's own badge.
          sig { returns(T::Hash[String, T.anything]) }
          def cop_config = config.for_cop("Metrics/BlockNesting")
        end
        # rubocop:enable Style/AccessModifierDeclarations

        class << self
          # Counting names across the project index is shared by every file checked against it.
          sig {
            returns(T.nilable([Rubydex::Graph, T::Hash[String, Integer], T::Hash[String, Integer], T::Set[String]]))
          }
          attr_accessor :cached_index_name_counts
        end

        # These cannot be moved into the caller unchanged: `return`, `yield`, `super` and `block_given?`
        # would act on the caller, `FormulaAudit/OnSystemConditionals` disallows `on_*` blocks in e.g.
        # `install` and memoised values are kept between calls, e.g. from a loop.
        def_node_search :unmovable?, <<~PATTERN
          {return yield super zsuper (send _ :block_given?) (or_asgn ivasgn _) (any_block (call _ /^on_/ ...) ...)}
        PATTERN

        def_node_search :rescued_variable_names, "(resbody _ (lvasgn $_) _)"

        def_node_matcher :formula_class?, "(class _ (const _ :Formula) _)"

        sig { params(node: RuboCop::AST::DefNode).void }
        def on_def(node)
          return if node.each_ancestor(:any_def, :any_block, :sclass).any?
          # A block parameter has no equivalent once the method is inlined.
          return if node.block_argument? || unmovable?(node)

          namespace = node.each_ancestor(:class, :module).first
          return if !namespace.is_a?(RuboCop::AST::ClassNode) && !namespace.is_a?(RuboCop::AST::ModuleNode)
          return if FORMULA_HOOK_METHODS.include?(node.method_name) && formula_class?(namespace)

          call = single_call(node)
          return unless call
          return if call.receiver && !call.self_receiver?

          name = node.method_name
          return unless call.each_ancestor(:class, :module).first.equal?(namespace)
          return if call.each_ancestor(:def).include?(node)

          # A method-level `rescue` or `ensure` needs a `begin` block once inlined, which reads badly in a condition.
          return if node.body&.type?(:rescue, :ensure) && in_condition?(call)

          return if rescue_variable_conflict?(call, node)

          return if !formula_class?(namespace) && !single_use_in_project_index?(namespace, name)
          return if inlining_exceeds_metrics?(call, node)

          add_offense(node.loc.keyword.join(node.loc.name), message: format(MSG, method: name))
        end

        private

        sig { params(call: RuboCop::AST::SendNode, node: RuboCop::AST::DefNode).returns(T::Boolean) }
        def rescue_variable_conflict?(call, node)
          # `Naming/RescuedExceptionsVariableName` stops renaming a rescued variable the caller already uses.
          caller_scope = call.each_ancestor(:any_def, :any_block).to_a.last
          return false unless caller_scope

          caller_names = caller_scope.each_descendant(:lvasgn, :argument).map { |variable| variable.children.first }
          caller_names.intersect?(rescued_variable_names(node).to_a)
        end

        sig { params(call: RuboCop::AST::SendNode).returns(T::Boolean) }
        def in_condition?(call)
          [call, *call.each_ancestor].each_cons(2)
                                     .take_while { |nodes| !nodes.fetch(1).type?(:any_def, :any_block) }
                                     .any? do |nodes|
            parent = nodes.fetch(1)
            parent.operator_keyword? || (parent.conditional? && parent.children.first.equal?(nodes.fetch(0)))
          end
        end

        sig { params(call: RuboCop::AST::SendNode, node: RuboCop::AST::DefNode).returns(T::Boolean) }
        def inlining_exceeds_metrics?(call, node)
          # Inlining should not push any enclosing method or block over an enabled `Metrics` limit
          # that would then need suppressing.
          return true if call.each_ancestor(:any_def, :any_block).any? do |scope|
            case scope
            when RuboCop::AST::BlockNode
              !scope.class_constructor? && inlining_exceeds_limit?("Metrics/BlockLength", scope, node)
            when RuboCop::AST::DefNode
              METHOD_METRICS.any? { |cop| inlining_exceeds_limit?(cop, scope, node) }
            end
          end

          max_nesting = config.for_enabled_cop("Metrics/BlockNesting")["Max"]
          return false if !max_nesting.is_a?(Integer) && !max_nesting.is_a?(Float)

          nesting = BlockNestingScore.new(config)
          nests = ->(nested) { nesting.consider_node?(nested) && nesting.count_if_block?(nested) }
          method_nesting = node.each_descendant.select(&nests).map do |nested|
            nested.each_ancestor.take_while { |ancestor| !ancestor.equal?(node) }.count(&nests) + 1
          end.max.to_i
          call.each_ancestor.count(&nests) + method_nesting > max_nesting
        end

        sig { params(node: RuboCop::AST::DefNode).returns(T.nilable(RuboCop::AST::SendNode)) }
        def single_call(node)
          ast = processed_source.ast
          return unless ast

          name = node.method_name
          references = ast.each_node(:call, :def, :any_sym, :str, :dstr).select do |reference|
            next false if reference.equal?(node)

            # Matching raises on string literals with invalid byte sequences, hence `scrub`.
            case reference.type
            when :send, :csend, :def
              reference.is_a?(RuboCop::AST::MethodIdentifierPredicates) && reference.method?(name)
            when :sym then reference.children.first == name
            when :str then reference.str_content.to_s.scrub.scan(IDENTIFIER_PATTERN).include?(name.to_s)
            else
              # `send(:"format_#{type}")` may call any method starting with `format_`.
              first = reference.child_nodes.first
              prefix = first.value.to_s.scrub[NAME_PREFIX_PATTERN] if first.is_a?(RuboCop::AST::StrNode)
              prefix.present? && name.start_with?(prefix)
            end
          end
          return if references.length != 1

          call = references.first
          return unless call.is_a?(RuboCop::AST::SendNode)

          call
        end

        sig {
          params(namespace: T.any(RuboCop::AST::ClassNode, RuboCop::AST::ModuleNode), name: Symbol).returns(T::Boolean)
        }
        def single_use_in_project_index?(namespace, name)
          index = project_index
          return false unless index

          declaration = resolve_constant_in_index(namespace.identifier)
          return false unless declaration.is_a?(Rubydex::Namespace)

          method = declaration.member("#{name}()")
          return false if !method.is_a?(Rubydex::Method) || method.public?

          definitions, references, symbols = index_name_counts(index)
          key = name.to_s
          definitions[key] == 1 && references[key] == 1 && !symbols.include?(key)
        end

        sig {
          params(cop_name: String, scope: T.any(RuboCop::AST::DefNode, RuboCop::AST::BlockNode),
                 node: RuboCop::AST::DefNode).returns(T::Boolean)
        }
        def inlining_exceeds_limit?(cop_name, scope, node)
          cop_config = config.for_enabled_cop(cop_name)
          max = cop_config["Max"]
          return false if !max.is_a?(Integer) && !max.is_a?(Float)

          name = scope.method_name.to_s
          return false if Array(cop_config["AllowedMethods"]).include?(name)
          return false if Array(cop_config["AllowedPatterns"]).any? do |pattern|
            Regexp.new(pattern).match?(name) if pattern.is_a?(String) || pattern.is_a?(Regexp)
          end

          total = case cop_name
          when "Metrics/BlockLength", "Metrics/MethodLength"
            [scope, node].sum do |method|
              Metrics::Utils::CodeLengthCalculator.new(
                method, processed_source,
                count_comments: cop_config["CountComments"],
                foldable_types: Array(cop_config["CountAsOne"]).map { |type| type.to_s.to_sym }
              ).calculate
            end
          when "Metrics/AbcSize"
            discount_repeated_attributes = !cop_config["CountRepeatedAttributes"]
            [scope, node].sum do |method|
              Metrics::Utils::AbcSizeCalculator.calculate(method, discount_repeated_attributes:).first
            end
          else
            score_class = if cop_name == "Metrics/CyclomaticComplexity"
              CyclomaticComplexityScore
            else
              PerceivedComplexityScore
            end
            score = score_class.new(config)
            complexity = [scope, node].sum do |method|
              score.reset_repeated_csend
              body = method.body
              body ? score.complexity(body) : 1
            end
            # Each method starts from a score of 1 but the inlined result only has one.
            complexity - 1
          end
          total > max
        end

        sig {
          params(index: Rubydex::Graph).returns([T::Hash[String, Integer], T::Hash[String, Integer], T::Set[String]])
        }
        def index_name_counts(index)
          cached = self.class.cached_index_name_counts
          return [cached[1], cached[2], cached[3]] if cached && cached[0].equal?(index)

          definitions = index.declarations
                             .grep(Rubydex::Method)
                             .map { |method| method.unqualified_name.delete_suffix("()") }
                             .tally
          references = index.method_references.map { |reference| reference.name.delete_suffix("()") }.tally
          # The index has no symbols, e.g. specs stubbing `receive(:name)`, so find them in the source.
          symbols = index.documents.flat_map do |document|
            path = URI::RFC2396_PARSER.unescape(document.uri.delete_prefix("file://"))
            next [] unless File.file?(path)

            File.read(path).scrub.scan(SYMBOL_PATTERN)
          end.flatten.compact.to_set
          self.class.cached_index_name_counts = [index, definitions, references, symbols]
          [definitions, references, symbols]
        end
      end
    end
  end
end
