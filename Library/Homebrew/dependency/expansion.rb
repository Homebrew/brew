# typed: strict
# frozen_string_literal: true

class Dependency
  class << self
    sig { returns(T.nilable(T::Array[T.any(String, Symbol)])) }
    attr_reader :expand_stack

    # Expand the dependencies of each dependent recursively, optionally yielding
    # `[dependent, dep]` pairs to allow callers to apply arbitrary filters to
    # the list.
    # The default filter, which is applied when a block is not given, omits
    # optionals and recommends based on what the dependent has asked for
    # `root_cache_key` caches the expansion of `dependent` itself and defaults
    # to `cache_key`, which is used for every recursive expansion.
    #
    # @api internal
    T::Sig::WithoutRuntime.sig {
      params(
        # CaskDependent may not be initialized yet, so we don't use a runtime sig
        dependent:       T.any(Formula, CaskDependent),
        deps:            T::Array[Dependency],
        cache_key:       T.nilable(String),
        root_cache_key:  T.nilable(String),
        cache_timestamp: T.nilable(Time),
        formula_cache:   T.nilable(T::Hash[Dependency, Formula]),
        block:           T.nilable(T.proc.params(arg0: T.any(Formula, CaskDependent),
                                                 arg1: Dependency).returns(T.nilable(Symbol))),
      ).returns(T::Array[Dependency])
    }
    def expand(dependent, deps = dependent.deps.to_a, cache_key: nil, root_cache_key: cache_key, cache_timestamp: nil,
               formula_cache: nil, &block)
      raise ArgumentError, "formula_cache requires cache_key" if formula_cache && cache_key.blank?

      # Keep track dependencies to avoid infinite cyclic dependency recursion.
      @expand_stack ||= T.let([], T.nilable(T::Array[T.any(String, Symbol)]))
      @expand_stack.push dependent.name

      begin
        if root_cache_key.present? && (entry = cache(root_cache_key, cache_timestamp:)[cache_id dependent])
          return entry.dup
        end

        expanded_deps = []

        deps.each do |dep|
          next if dependent.name == dep.name

          case action(dependent, dep, &block)
          when Dependable::PRUNE
            next
          when Dependable::SKIP
            next if @expand_stack.include? dep.name

            expanded_deps.concat(expand(formula_for_dependency(dep, formula_cache),
                                        cache_key:, cache_timestamp:, formula_cache:,
                                        &block))
          when Dependable::KEEP_BUT_PRUNE_RECURSIVE_DEPS
            expanded_deps << dep
          else
            next if @expand_stack.include? dep.name

            dep_formula = formula_for_dependency(dep, formula_cache)
            expanded_deps.concat(expand(dep_formula, cache_key:, cache_timestamp:, formula_cache:, &block))

            # Fixes names for renamed/aliased formulae.
            dep = dep.dup_with_formula_name(dep_formula)
            expanded_deps << dep
          end
        end

        expanded_deps = merge_repeats(expanded_deps)
        cache(root_cache_key, cache_timestamp:)[cache_id dependent] = expanded_deps.dup if root_cache_key.present?
        expanded_deps
      ensure
        @expand_stack.pop
      end
    end

    # CaskDependent may not be initialized yet, so we don't use a runtime sig
    T::Sig::WithoutRuntime.sig {
      params(
        dependent: T.any(Formula, CaskDependent),
        dep:       Dependency,
        block:     T.nilable(T.proc.params(arg0: T.any(Formula, CaskDependent),
                                           arg1: Dependency).returns(T.nilable(Symbol))),
      ).returns(T.nilable(Symbol))
    }
    def action(dependent, dep, &block)
      if block
        yield dependent, dep
      elsif dep.optional? || dep.recommended?
        Dependable::PRUNE unless T.cast(dependent, Formula).build.with?(dep)
      end
    end

    private

    sig { params(dep: Dependency, formula_cache: T.nilable(T::Hash[Dependency, Formula])).returns(Formula) }
    def formula_for_dependency(dep, formula_cache)
      return dep.to_formula unless formula_cache

      formula_cache[dep] ||= dep.to_formula
    end
  end
end
