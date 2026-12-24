# typed: strict
# frozen_string_literal: true

require "rubocop-ast"

module Tapioca
  module Extensions
    # Records the node patterns that modules define methods from and the keywords that have defaults,
    # as those methods do not retain them.
    module NodePattern
      Patterns = T.type_alias do
        T::Hash[T::Module[T.anything], T::Hash[Symbol, [::RuboCop::AST::NodePattern, T::Array[Symbol]]]]
      end

      @matchers = T.let({}.compare_by_identity, Patterns)
      @searches = T.let({}.compare_by_identity, Patterns)

      class << self
        sig { returns(Patterns) }
        attr_reader :matchers

        sig { returns(Patterns) }
        attr_reader :searches
      end

      # The runtime wrapper of a `sig` would add a frame between these methods and the caller of the macro.
      T::Sig::WithoutRuntime.sig {
        params(base: T::Module[T.anything], method_name: Symbol, defaults: T.anything).returns(Symbol)
      }
      def def_node_matcher(base, method_name, **defaults)
        T.bind(self, ::RuboCop::AST::NodePattern)
        (NodePattern.matchers[base] ||= {})[method_name] = [self, defaults.keys]
        self.definition_location ||= caller_locations(2, 1)&.first
        super
      end

      T::Sig::WithoutRuntime.sig {
        params(base: T::Module[T.anything], method_name: Symbol, defaults: T.anything).returns(Symbol)
      }
      def def_node_search(base, method_name, **defaults)
        T.bind(self, ::RuboCop::AST::NodePattern)
        (NodePattern.searches[base] ||= {})[method_name] = [self, defaults.keys]
        self.definition_location ||= caller_locations(2, 1)&.first
        super
      end

      ::RuboCop::AST::NodePattern.prepend(self)
    end
  end
end
