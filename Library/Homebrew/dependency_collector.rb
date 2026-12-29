# typed: strict
# frozen_string_literal: true

require "dependency"
require "dependencies"
require "requirement"
require "requirements"
require "cacheable"

# A dependency is a formula that another formula needs to install.
# A requirement is something other than a formula that another formula
# needs to be present. This includes external language modules,
# command-line tools in the path, or any arbitrary predicate.
#
# The `depends_on` method in the formula DSL is used to declare
# dependencies and requirements.

# This class is used by `depends_on` in the formula DSL to turn dependency
# specifications into the proper kinds of dependencies and requirements.
class DependencyCollector
  extend T::Generic
  extend Cacheable

  Cache = type_template { { fixed: T::Hash[T.untyped, T.untyped] } }

  sig { returns(Dependencies) }
  attr_reader :deps

  sig { returns(Requirements) }
  attr_reader :requirements

  sig { void }
  def initialize
    # Ensure this is synced with `initialize_dup` and `freeze` (excluding simple objects like integers and booleans)
    @deps = T.let(Dependencies.new, Dependencies)
    @requirements = T.let(Requirements.new, Requirements)

    init_global_dep_tree_if_needed!
  end

  sig { override.params(other: DependencyCollector).void }
  def initialize_dup(other)
    super
    @deps = @deps.dup
    @requirements = @requirements.dup
  end

  sig { void }
  def freeze
    @deps.freeze
    @requirements.freeze
    super
  end

  sig { params(spec: T.untyped).returns(T.untyped) }
  def add(spec)
    case dep = fetch(spec)
    when Array
      dep.compact.each { |dep| @deps << dep }
    when Dependency
      @deps << dep
    when Requirement
      @requirements << dep
    when nil
      # no-op when we have a nil value
      nil
    else
      raise ArgumentError, "DependencyCollector#add passed something that isn't a Dependency or Requirement!"
    end
    dep
  end

  sig { params(spec: T.untyped).returns(T.untyped) }
  def fetch(spec)
    self.class.cache.fetch(cache_key(spec)) { |key| self.class.cache[key] = build(spec) }
  end

  sig { params(spec: T.untyped).returns(T.untyped) }
  def cache_key(spec)
    if spec.is_a?(Resource)
      if spec.download_strategy <= CurlDownloadStrategy
        extension = File.extname(resource_url(spec)).split("?").first
        return "#{spec.download_strategy}#{extension}#{spec.test?}"
      end

      return [spec.download_strategy, spec.test?]
    end
    spec
  end

  sig { params(spec: T.untyped).returns(T.untyped) }
  def build(spec)
    spec, tags = spec.is_a?(Hash) ? spec.first : spec
    tags = Array(tags)
    raise ArgumentError, "Implicit dependencies cannot be manually specified" if tags.include?(:implicit)

    case spec
    when String
      Dependency.new(spec, tags)
    when Resource
      resource_dep(spec, tags)
    when Symbol
      parse_symbol_spec(spec, tags)
    when Requirement, Dependency
      spec
    when Class
      raise TypeError, "#{spec.inspect} is not a Requirement subclass" unless spec < Requirement

      spec.new(tags)
    end
  end

  sig { params(related_formula_names: T::Set[String]).returns(T.nilable(Dependency)) }
  def gcc_dep_if_needed(related_formula_names); end

  sig { params(related_formula_names: T::Set[String]).returns(T.nilable(Dependency)) }
  def glibc_dep_if_needed(related_formula_names); end

  # Dependencies that `Formula#add_global_deps_to_spec` adds to every formula.
  sig { params(related_formula_names: T::Set[String]).returns(T::Array[Dependency]) }
  def global_deps_if_needed(related_formula_names)
    [gcc_dep_if_needed(related_formula_names), glibc_dep_if_needed(related_formula_names)].compact
  end

  # Names implicitly added to any formula's deps right now. `downloads` includes the
  # names that are only added to formulae with downloads that need them.
  sig { params(downloads: T::Boolean).returns(T::Set[String]) }
  def implicit_dependency_names(downloads: false)
    deps = global_deps_if_needed(Set.new)
    deps += [strategy_deps([]), extension_deps([])].flat_map(&:values).filter_map(&:call) if downloads
    deps.to_set(&:name)
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def git_dep_if_needed(tags)
    require "utils/git"
    return if Utils::Git.available?

    Dependency.new("git", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(Dependency) }
  def curl_dep_if_needed(tags)
    Dependency.new("curl", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def subversion_dep_if_needed(tags)
    require "utils/svn"
    return if Utils::Svn.available?

    Dependency.new("subversion", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def cvs_dep_if_needed(tags)
    Dependency.new("cvs", [*tags, :implicit]) unless which("cvs")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def xz_dep_if_needed(tags)
    Dependency.new("xz", [*tags, :implicit]) unless which("xz")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def zstd_dep_if_needed(tags)
    Dependency.new("zstd", [*tags, :implicit]) unless which("zstd")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def unzip_dep_if_needed(tags)
    Dependency.new("unzip", [*tags, :implicit]) unless which("unzip")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def bzip2_dep_if_needed(tags)
    Dependency.new("bzip2", [*tags, :implicit]) unless which("bzip2")
  end

  sig { returns(T::Boolean) }
  def self.tar_needs_xz_dependency?
    !new.xz_dep_if_needed([]).nil?
  end

  sig { returns(T::Boolean) }
  def self.tar_needs_bzip2_dependency?
    !new.bzip2_dep_if_needed([]).nil?
  end

  private

  sig { void }
  def init_global_dep_tree_if_needed!; end

  sig { params(spec: Symbol, tags: T::Array[T.any(String, Symbol)]).returns(Requirement) }
  def parse_symbol_spec(spec, tags)
    # When modifying this list of supported requirements, consider
    # whether `Homebrew::API::Formula::FormulaStructGenerator::API_SUPPORTED_REQUIREMENTS` should also be changed.
    case spec
    when :arch          then ArchRequirement.new(T.cast(tags, T::Array[Symbol]))
    when :linux         then LinuxRequirement.new(tags)
    when :macos         then MacOSRequirement.new(tags)
    when :maximum_macos then MacOSRequirement.new(tags, comparator: "<=")
    when :xcode         then XcodeRequirement.new(tags)
    else
      raise ArgumentError, "Unsupported special dependency: #{spec.inspect}"
    end
  end

  sig { params(spec: Resource, tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(T.any(Dependency, T::Array[T.nilable(Dependency)]))) }
  def resource_dep(spec, tags)
    tags << :build unless spec.test?
    tags << :test
    strategy = spec.download_strategy
    return if strategy.nil?

    strategy_dep = strategy_deps(tags).find { |needs_dep, _| strategy <= needs_dep }&.last&.call
    if strategy <= HomebrewCurlDownloadStrategy
      [strategy_dep, parse_url_spec(resource_url(spec), tags)]
    elsif strategy <= NoUnzipCurlDownloadStrategy
      # ensure NoUnzip never adds any dependencies
    elsif strategy <= CurlDownloadStrategy
      parse_url_spec(resource_url(spec), tags)
    elsif strategy < AbstractDownloadStrategy
      # allow unknown strategies to pass through
      strategy_dep
    else
      raise TypeError, "#{strategy.inspect} is not an AbstractDownloadStrategy subclass"
    end
  end

  sig { params(spec: Resource).returns(String) }
  def resource_url(spec)
    url = spec.url
    raise ArgumentError, "Resource #{spec.name} has no URL" if url.nil?

    url
  end

  sig { params(url: String, tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def parse_url_spec(url, tags)
    extension_deps(tags)[File.extname(url)]&.call
  end

  # Dependencies to download with each strategy. These are procs as checking whether
  # one is needed can be slow.
  sig {
    params(tags: T::Array[T.any(String, Symbol)])
      .returns(T::Hash[T.class_of(AbstractDownloadStrategy), T.proc.returns(T.nilable(Dependency))])
  }
  def strategy_deps(tags)
    {
      HomebrewCurlDownloadStrategy => -> { curl_dep_if_needed(tags) },
      GitDownloadStrategy          => -> { git_dep_if_needed(tags) },
      SubversionDownloadStrategy   => -> { subversion_dep_if_needed(tags) },
      MercurialDownloadStrategy    => -> { Dependency.new("mercurial", [*tags, :implicit]) },
      FossilDownloadStrategy       => -> { Dependency.new("fossil", [*tags, :implicit]) },
      BazaarDownloadStrategy       => -> { Dependency.new("breezy", [*tags, :implicit]) },
      CVSDownloadStrategy          => -> { cvs_dep_if_needed(tags) },
    }
  end

  # Dependencies to unpack downloads with each file extension.
  sig {
    params(tags: T::Array[T.any(String, Symbol)])
      .returns(T::Hash[String, T.proc.returns(T.nilable(Dependency))])
  }
  def extension_deps(tags)
    {
      ".xz"  => -> { xz_dep_if_needed(tags) },
      ".zst" => -> { zstd_dep_if_needed(tags) },
      ".zip" => -> { unzip_dep_if_needed(tags) },
      ".bz2" => -> { bzip2_dep_if_needed(tags) },
      ".lha" => -> { Dependency.new("lha", [*tags, :implicit]) },
      ".lzh" => -> { Dependency.new("lha", [*tags, :implicit]) },
      ".lz"  => -> { Dependency.new("lzip", [*tags, :implicit]) },
      ".rar" => -> { Dependency.new("libarchive", [*tags, :implicit]) },
      ".7z"  => -> { Dependency.new("p7zip", [*tags, :implicit]) },
    }
  end
end

require "extend/os/dependency_collector"
