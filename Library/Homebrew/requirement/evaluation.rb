# typed: strict
# frozen_string_literal: true

class Requirement
  # Overriding {#satisfied?} is unsupported.
  # Pass a block or boolean to the satisfy DSL method instead.
  sig {
    params(
      env:          T.nilable(String),
      cc:           T.nilable(String),
      build_bottle: T::Boolean,
      bottle_arch:  T.nilable(String),
    ).returns(T::Boolean)
  }
  def satisfied?(env: nil, cc: nil, build_bottle: false, bottle_arch: nil)
    satisfy = self.class.satisfy
    return true unless satisfy

    satisfied_result = satisfy.yielder(env:, cc:, build_bottle:, bottle_arch:) do |p|
      raise ArgumentError, "#{self.class} `satisfy` requires a block when given options" if p.nil?

      instance_eval(&p)
    end
    @satisfied_result = T.let(satisfied_result, Object)
    return false unless @satisfied_result

    true
  end

  sig { returns(T.nilable(Pathname)) }
  def satisfied_result_parent
    return unless @satisfied_result.is_a?(Pathname)

    parent = Utils::Path.resolved_path(@satisfied_result).parent
    cellar_regex = Regexp.escape(HOMEBREW_CELLAR.to_s)
    if parent.to_s =~ %r{^#{cellar_regex}/(#{HOMEBREW_PACKAGE_NAME_REGEX.source})/[^/]+/(s?bin)/?$}o
      parent = HOMEBREW_PREFIX/"opt/#{Regexp.last_match(1)}/#{Regexp.last_match(2)}"
    end
    parent
  end

  # Pass a block to the env DSL method instead of overriding.
  sig(:final) {
    params(
      env:          T.nilable(String),
      cc:           T.nilable(String),
      build_bottle: T::Boolean,
      bottle_arch:  T.nilable(String),
    ).void
  }
  def modify_build_environment(env: nil, cc: nil, build_bottle: false, bottle_arch: nil)
    satisfied?(env:, cc:, build_bottle:, bottle_arch:)
    env_block = env_proc
    instance_eval(&env_block) if env_block

    # XXX If the satisfy block returns a Pathname, then make sure that it
    # remains available on the PATH. This makes requirements like
    #   satisfy { which("executable") }
    # work, even under superenv where "executable" wouldn't normally be on the
    # PATH.
    parent = satisfied_result_parent
    return unless parent
    return if ["#{HOMEBREW_PREFIX}/bin", "#{HOMEBREW_PREFIX}/sbin"].include?(parent.to_s)
    return if PATH.new(ENV.fetch("PATH")).include?(parent.to_s)

    ENV.prepend_path("PATH", parent)
  end

  # Helper class for evaluating whether a requirement is satisfied.
  class Satisfier
    sig { params(options: T.nilable(T.any(T::Boolean, T::Hash[Symbol, T.anything], Satisfier)), block: T.nilable(T.proc.returns(T.anything))).void }
    def initialize(options, &block)
      case options
      when Hash
        @options = T.let({ build_env: true }.merge(options), T.nilable(T::Hash[Symbol, T.anything]))
      else
        @satisfied = T.let(options, T.anything)
      end
      @proc = block
    end

    sig {
      params(
        env:          T.nilable(String),
        cc:           T.nilable(String),
        build_bottle: T::Boolean,
        bottle_arch:  T.nilable(String),
        block:        T.proc.params(arg0: T.nilable(T.proc.returns(T.anything))).returns(T.anything),
      ).returns(T.untyped)
    }
    def yielder(env: nil, cc: nil, build_bottle: false, bottle_arch: nil, &block)
      if instance_variable_defined?(:@satisfied)
        @satisfied = T.let(@satisfied, T.anything)
        @satisfied
      elsif (@options = T.let(@options, T.nilable(T::Hash[Symbol, T.anything]))) &&
            @options[:build_env]
        require "extend/ENV"
        ENV.with_build_environment(
          env:, cc:, build_bottle:, bottle_arch:,
        ) do
          yield @proc
        end
      else
        yield @proc
      end
    end
  end
  private_constant :Satisfier

  class << self
    require "cask_dependent"

    # Expand the requirements of dependent recursively, optionally yielding
    # `[dependent, req]` pairs to allow callers to apply arbitrary filters to
    # the list.
    # The default filter, which is applied when a block is not given, omits
    # optionals and recommends based on what the dependent has asked for.
    # Only the full expansion of `dependent` is cached. `root_cache_key`
    # selects its cache, defaults to `cache_key` and disables caching when blank.
    sig {
      params(
        dependent:      T.any(Formula, CaskDependent, SoftwareSpec),
        cache_key:      T.nilable(String),
        root_cache_key: T.nilable(String),
        block:          T.nilable(T.proc.params(arg0: T.any(Formula, CaskDependent, SoftwareSpec),
                                                arg1: Requirement).returns(T.nilable(Symbol))),
      ).returns(Requirements)
    }
    def expand(dependent, cache_key: nil, root_cache_key: cache_key, &block)
      if root_cache_key.present? && (entry = cache.dig(root_cache_key, cache_id(dependent)))
        return entry.dup
      end

      reqs = Requirements.new

      formulae = T.let(dependent.recursive_dependencies.map(&:to_formula),
                       T::Array[T.any(Formula, CaskDependent, SoftwareSpec)])
      formulae.unshift(dependent)

      formulae.each do |f|
        f.requirements.each do |req|
          next if prune?(f, req, &block)

          reqs << req
        end
      end

      if root_cache_key.present?
        cache[root_cache_key] ||= {}
        cache[root_cache_key][cache_id dependent] = reqs.dup
      end
      reqs
    end

    sig {
      params(
        dependent: T.any(Formula, CaskDependent, SoftwareSpec),
        req:       Requirement,
        block:     T.nilable(T.proc.params(arg0: T.any(Formula, CaskDependent, SoftwareSpec),
                                           arg1: Requirement).returns(T.nilable(Symbol))),
      ).returns(T::Boolean)
    }
    def prune?(dependent, req, &block)
      if block
        yield(dependent, req) == Dependable::PRUNE
      elsif req.optional? || req.recommended?
        !T.cast(dependent, Formula).build.with?(req)
      else
        false
      end
    end

    private

    sig { params(dependent: T.untyped).returns(String) }
    def cache_id(dependent)
      "#{dependent.full_name}_#{dependent.class}"
    end
  end
end
