# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      class SingleUseMethod
        private

        sig {
          params(namespace: T.any(RuboCop::AST::ClassNode, RuboCop::AST::ModuleNode), name: Symbol).returns(T::Boolean)
        }
        def single_use_in_project_index?(namespace, name)
          return false unless project_index

          declaration = resolve_constant_in_index(namespace.identifier)
          return false unless declaration.is_a?(Rubydex::Namespace)

          method = declaration.member("#{name}()")
          return false if !method.is_a?(Rubydex::Method) || method.public?

          definitions, references, symbols = index_name_counts
          definitions[name.to_s] == 1 && references[name.to_s] == 1 && !symbols.include?(name.to_s)
        end

        sig {
          params(cop_name: String, scope: T.any(RuboCop::AST::DefNode, RuboCop::AST::BlockNode),
                 node: RuboCop::AST::DefNode).returns(T::Boolean)
        }
        def inlining_exceeds_length?(cop_name, scope, node)
          max_length = enabled_metrics_max(cop_name, scope)
          return false if max_length.nil?

          cop_config = config.for_cop(cop_name)
          length = [scope, node].sum do |method|
            Metrics::Utils::CodeLengthCalculator.new(
              method, processed_source,
              count_comments: cop_config["CountComments"],
              foldable_types: Array(cop_config["CountAsOne"]).map(&:to_sym)
            ).calculate
          end
          length > max_length
        end

        # The `Max` of an enabled `Metrics` cop, unless it allows the method or block by name.
        sig {
          params(cop_name: String, scope: T.any(RuboCop::AST::DefNode, RuboCop::AST::BlockNode))
            .returns(T.nilable(T.any(Integer, Float)))
        }
        def enabled_metrics_max(cop_name, scope)
          cop_config = config.for_enabled_cop(cop_name)
          name = scope.method_name.to_s
          return if Array(cop_config["AllowedMethods"]).include?(name)
          return if Array(cop_config["AllowedPatterns"]).any? { |pattern| Regexp.new(pattern).match?(name) }

          cop_config["Max"]
        end

        sig { returns([T::Hash[String, Integer], T::Hash[String, Integer], T::Set[String]]) }
        def index_name_counts
          cached = self.class.cached_index_name_counts
          return [cached[1], cached[2], cached[3]] if cached && cached[0].equal?(project_index)

          definitions = project_index.declarations
                                     .grep(Rubydex::Method)
                                     .map { |method| method.unqualified_name.delete_suffix("()") }
                                     .tally
          references = project_index.method_references.map { |reference| reference.name.delete_suffix("()") }.tally
          # The index has no symbols, e.g. specs stubbing `receive(:name)`, so find them in the source.
          symbols = project_index.documents.flat_map do |document|
            path = URI::RFC2396_PARSER.unescape(document.uri.delete_prefix("file://"))
            next [] unless File.file?(path)

            File.read(path).scrub.scan(SYMBOL_PATTERN)
          end.flatten.compact.to_set
          self.class.cached_index_name_counts = [project_index, definitions, references, symbols]
          [definitions, references, symbols]
        end
      end
    end
  end
end
