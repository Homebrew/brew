# typed: strict
# frozen_string_literal: true

require "utils/output"

class BottleSpecification
  include Utils::Output::Mixin

  # Relocatable cellar using placeholders, e.g. `@@HOMEBREW_PREFIX@@`.
  # Requires relocating text files and binaries.
  ANY_CELLAR = :any

  # Relocatable cellar using placeholders, e.g. `@@HOMEBREW_PREFIX@@`.
  # Does not need to relocate binaries but still relocates text files.
  ANY_SKIP_RELOCATION_CELLAR = :any_skip_relocation

  RELOCATABLE_CELLARS = T.let([ANY_CELLAR, ANY_SKIP_RELOCATION_CELLAR].freeze, T::Array[Symbol])

  SHA256_REGEX = /\A[a-f0-9]{64}\z/i

  sig { returns(T.nilable(Tap)) }
  attr_accessor :tap

  sig { returns(Utils::Bottles::Collector) }
  attr_reader :collector

  sig { returns(T::Hash[Symbol, T.untyped]) }
  attr_reader :root_url_specs

  sig { returns(String) }
  attr_reader :repository

  sig { void }
  def initialize
    @rebuild = T.let(0, Integer)
    @manifest_sha256 = T.let(nil, T.nilable(String))
    @repository = T.let(Homebrew::DEFAULT_REPOSITORY, String)
    @collector = T.let(Utils::Bottles::Collector.new, Utils::Bottles::Collector)
    @root_url_specs = T.let({}, T::Hash[Symbol, T.untyped])
    @root_url = T.let(nil, T.nilable(String))
  end

  sig { params(val: T.nilable(Integer)).returns(Integer) }
  def rebuild(val = nil)
    return @rebuild if val.nil?

    @rebuild = val
  end

  # The SHA-256 of the GitHub Packages image index that lists every bottle
  # in this block. The index is fetched by this digest, not by its mutable
  # tag, and checked against it.
  sig { params(val: T.nilable(String)).returns(T.nilable(String)) }
  def manifest_sha256(val = nil)
    return @manifest_sha256 if val.nil?

    odie "Invalid manifest_sha256: #{val}" unless val.match?(SHA256_REGEX)

    @manifest_sha256 = val.downcase
  end

  sig { params(var: T.nilable(String), specs: T::Hash[Symbol, T.untyped]).returns(String) }
  def root_url(var = nil, specs = {})
    if var.nil?
      @root_url ||= if (github_packages_url = GitHubPackages.root_url_if_match(Homebrew::EnvConfig.bottle_domain))
        github_packages_url
      else
        Homebrew::EnvConfig.bottle_domain
      end
    else
      @root_url = if (github_packages_url = GitHubPackages.root_url_if_match(var))
        github_packages_url
      else
        var
      end
      @root_url_specs.merge!(specs)
      @root_url
    end
  end

  sig { override.params(other: BasicObject).returns(T::Boolean) }
  def ==(other)
    case other
    when BottleSpecification
      rebuild == other.rebuild && manifest_sha256 == other.manifest_sha256 && collector == other.collector &&
        root_url == other.root_url && root_url_specs == other.root_url_specs && tap == other.tap
    else false
    end
  end
  alias eql? ==
end

require_relative "bottle_specification/tags"

require "extend/os/bottle_specification"
