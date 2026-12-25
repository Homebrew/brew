# typed: strict
# frozen_string_literal: true

require "forwardable"

module Tapioca
  module Extensions
    # Records what `Forwardable` methods delegate to, as the methods it defines do not retain it.
    module Forwardable
      Delegations = T.type_alias { T::Hash[T::Module[T.anything], T::Hash[Symbol, [String, Symbol]]] }

      @delegations = T.let({}.compare_by_identity, Delegations)

      class << self
        # The accessor and method that each method of a module delegates to.
        sig { returns(Delegations) }
        attr_reader :delegations
      end

      T::Sig::WithoutRuntime.sig {
        params(accessor: T.any(String, Symbol), method: Symbol, ali: Symbol).returns(T.nilable(Symbol))
      }
      def def_instance_delegator(accessor, method, ali = method)
        T.bind(self, T::Module[T.anything])
        (Forwardable.delegations[self] ||= {})[ali] = [accessor.to_s, method]
        super
      end
      # `Forwardable` aliases its own method, which would otherwise not be recorded.
      alias def_delegator def_instance_delegator

      ::Forwardable.prepend(self)
    end
  end
end
