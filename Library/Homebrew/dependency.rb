# typed: strict
# frozen_string_literal: true

require "dependable"
require "utils"
require "utils/path"

# A dependency on another Homebrew formula.
#
# @api internal
class Dependency
  include Dependable

  # The name used in the formula's dependency declaration.
  # @api public
  sig { returns(String) }
  attr_reader :name

  sig { returns(T.nilable(Tap)) }
  attr_reader :tap

  sig { override.returns(T::Array[T.any(Symbol, String, T::Array[T.untyped])]) }
  attr_reader :tags

  sig { params(name: String, tags: T.any(String, Symbol, T::Array[T.untyped], T::Hash[Symbol, T.anything])).void }
  def initialize(name, tags = [])
    @name = name
    @tags = T.let(Array(tags), T::Array[T.any(Symbol, String)])
    @tap = T.let(nil, T.nilable(Tap))

    return unless (tap_with_name = Tap.with_formula_name(name))

    @tap, = tap_with_name
  end

  sig { override.params(other: BasicObject).returns(T::Boolean) }
  def ==(other)
    case other
    when Dependency
      name == other.name && tags == other.tags
    else false
    end
  end
  alias eql? ==

  sig { override.returns(Integer) }
  def hash
    [name, tags].hash
  end

  # The stable install path for the declared dependency name.
  # @api public
  sig { returns(Pathname) }
  def opt_prefix = Utils::Path.formula_opt_prefix(name)

  # The `bin` directory under {#opt_prefix}.
  # @api public
  sig { returns(Pathname) }
  def opt_bin = Utils::Path.formula_opt_bin(name)

  # The `lib` directory under {#opt_prefix}.
  # @api public
  sig { returns(Pathname) }
  def opt_lib = Utils::Path.formula_opt_lib(name)

  # The `include` directory under {#opt_prefix}.
  # @api public
  sig { returns(Pathname) }
  def opt_include = Utils::Path.formula_opt_include(name)

  # The `libexec` directory under {#opt_prefix}.
  # @api public
  sig { returns(Pathname) }
  def opt_libexec = Utils::Path.formula_opt_libexec(name)

  sig { override.returns(T::Array[String]) }
  def option_names
    [Utils.name_from_full_name(name)].freeze
  end

  sig { overridable.returns(T::Boolean) }
  def uses_from_macos?
    false
  end

  sig { returns(String) }
  def to_s = name

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}: #{name.inspect} #{tags.inspect}>"
  end

  sig { params(formula: Formula).returns(T.self_type) }
  def dup_with_formula_name(formula)
    self.class.new(formula.full_name.to_s, tags)
  end

  class << self
    sig { params(key: T.nilable(String), cache_timestamp: T.nilable(Time)).returns(T::Hash[T.any(String, Symbol), T.untyped]) }
    def cache(key, cache_timestamp: nil)
      @cache = T.let(@cache, T.nilable(T::Hash[Symbol, T.untyped]))
      @cache ||= { timestamped: {}, not_timestamped: {} }

      if cache_timestamp
        @cache[:timestamped][cache_timestamp] ||= {}
        @cache[:timestamped][cache_timestamp][key] ||= {}
      else
        @cache[:not_timestamped][key] ||= {}
      end
    end

    sig { void }
    def clear_cache
      return unless @cache

      # No need to clear the timestamped cache as it's timestamped, and doing so causes problems in `expand`.
      # See https://github.com/Homebrew/brew/pull/20896#issuecomment-3419257460
      @cache[:not_timestamped].clear
    end

    sig { params(key: T.nilable(String), cache_timestamp: T.nilable(Time)).void }
    def delete_timestamped_cache_entry(key, cache_timestamp)
      return unless @cache
      return unless (timestamp_entry = @cache[:timestamped][cache_timestamp])

      timestamp_entry.delete(key)
      @cache[:timestamped].delete(cache_timestamp) if timestamp_entry.empty?
    end

    private

    # CaskDependent may not be initialized yet, so we don't use a runtime sig
    T::Sig::WithoutRuntime.sig { params(dependent: T.any(Formula, CaskDependent)).returns(String) }
    def cache_id(dependent)
      "#{dependent.full_name}_#{dependent.class}"
    end
  end
end

require_relative "dependency/installation"
require_relative "dependency/expansion"
require_relative "dependency/merging"
require "dependency/uses_from_macos_dependency"
