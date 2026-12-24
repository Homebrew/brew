# typed: strict
# frozen_string_literal: true

require "keg"
require "formula"
require "linkage_cache_store"
require "utils/output"

# Check for broken/missing linkage in a formula's keg.
class LinkageChecker
  include Utils::Output::Mixin

  sig { returns(Keg) }
  attr_reader :keg

  sig { returns(T.nilable(Formula)) }
  attr_reader :formula

  sig { returns(LinkageCacheStore) }
  attr_reader :store

  sig { returns(T::Array[String]) }
  attr_reader :indirect_deps, :undeclared_deps, :unwanted_system_dylibs

  sig { returns(T::Set[String]) }
  attr_reader :system_dylibs, :broken_dylibs

  sig { returns(T::Hash[String, T::Array[String]]) }
  attr_reader :broken_deps

  sig {
    params(
      keg: Keg, formula: T.nilable(Formula),
      cache_db: CacheStoreDatabase[String, T::Hash[T.any(String, Symbol), T.anything]],
      rebuild_cache: T::Boolean, stop_at_untrusted: T::Boolean
    ).void
  }
  def initialize(keg, formula = nil, cache_db:, rebuild_cache: false, stop_at_untrusted: false)
    @keg = keg
    formula ||= resolve_formula(keg)
    @formula = formula
    @stop_at_untrusted = stop_at_untrusted
    @store = T.let(LinkageCacheStore.new(keg.to_s, cache_db), LinkageCacheStore)

    @system_dylibs    = T.let(Set.new, T::Set[String])
    @broken_dylibs    = T.let(Set.new, T::Set[String])
    @variable_dylibs  = T.let(Set.new, T::Set[String])
    @brewed_dylibs    = T.let({}, T::Hash[String, T::Set[String]])
    @reverse_links    = T.let({}, T::Hash[String, T::Set[String]])
    @broken_deps      = T.let({}, T::Hash[String, T::Array[String]])
    @indirect_deps    = T.let([], T::Array[String])
    @undeclared_deps  = T.let([], T::Array[String])
    @unnecessary_deps = T.let([], T::Array[String])
    @no_linkage_deps  = T.let([], T::Array[String])
    @unexpected_linkage_deps = T.let([], T::Array[String])
    @unwanted_system_dylibs = T.let([], T::Array[String])
    @version_conflict_deps = T.let([], T::Array[String])
    @files_missing_rpaths = T.let([], T::Array[String])
    @executable_path_dylibs = T.let([], T::Array[String])

    check_dylibs(rebuild_cache:)
  end

  sig { params(test: T::Boolean, strict: T::Boolean).returns(T::Boolean) }
  def broken_library_linkage?(test: false, strict: false)
    raise ArgumentError, "Strict linkage checking requires test mode to be enabled." if strict && !test

    issues = [@broken_deps, @broken_dylibs]
    if test
      issues += [@unwanted_system_dylibs, @version_conflict_deps, @indirect_deps,
                 @unexpected_linkage_deps, @undeclared_deps]
      issues += [@files_missing_rpaths, @executable_path_dylibs] if strict
    end
    issues.any?(&:present?)
  end

  private

  sig { params(file: String).returns(T::Boolean) }
  def broken_dylibs_allowed?(file)
    formula = self.formula
    return false if formula.nil?

    case formula.name
    when "julia"
      file.start_with?("#{formula.prefix.realpath}/share/julia/compiled/")
    when "cyan"
      prefix_pattern = formula.prefix.realpath.to_s
      file.match?(
        %r{\A#{Regexp.escape(prefix_pattern)}/libexec/lib/python\d+\.\d+/site-packages/cyan/extras/},
      )
    else
      false
    end
  end
end

require_relative "linkage_checker/output"
require_relative "linkage_checker/libraries"
require_relative "linkage_checker/dependencies"

require "extend/os/linkage_checker"
