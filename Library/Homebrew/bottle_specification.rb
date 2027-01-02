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

  # Verified at shorter prefixes. Raw binary paths still need in-place patching.
  ANY_SHORTER_CELLAR = :any_shorter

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

  sig { returns(T::Boolean) }
  def default_root_url?
    [HOMEBREW_BOTTLE_DEFAULT_DOMAIN.to_s, "#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/bottles"].include?(root_url)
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

  sig { params(tag: Utils::Bottles::Tag).returns(T.any(Symbol, String)) }
  def tag_to_cellar(tag = Utils::Bottles.tag)
    cellar = collector.specification_for(tag)&.cellar
    return tag.default_cellar if cellar.nil? || cellar == ANY_SHORTER_CELLAR

    cellar
  end

  # Whether bottles built in the default prefix can be installed here.
  sig { returns(T::Boolean) }
  def self.compatible_locations? = new.compatible_locations?

  sig {
    params(tag: Utils::Bottles::Tag, built_prefix: T.nilable(String), padded_prefix: T::Boolean)
      .returns(T::Boolean)
  }
  def compatible_locations?(tag: Utils::Bottles.tag, built_prefix: nil, padded_prefix: false)
    return false if padded_prefix && built_prefix.nil?

    cellar = padded_prefix ? "#{built_prefix}/Cellar" : tag_to_cellar(tag)

    return true if RELOCATABLE_CELLARS.include?(cellar)

    prefix = Pathname(cellar.to_s).parent.to_s

    # Raw prefix strings are patched in place, so the byte length decides.
    relocatable = !Homebrew::EnvConfig.no_relocate_build_prefix?
    cellar_relocatable = relocatable && cellar.to_s.bytesize >= HOMEBREW_CELLAR.to_s.bytesize
    prefix_relocatable = relocatable && prefix.bytesize >= HOMEBREW_PREFIX.to_s.bytesize

    compatible_cellar = cellar == HOMEBREW_CELLAR.to_s || cellar_relocatable
    compatible_prefix = prefix == HOMEBREW_PREFIX.to_s || prefix_relocatable

    compatible_cellar && compatible_prefix
  end

  # Does the {Bottle} this {BottleSpecification} belongs to need to be relocated?
  #
  # This will always return false on Linux unless a `tab` is provided that
  # reports the bottle was built with Homebrew 5.1.15 or newer. The caller must
  # make sure that the provided `tab` is for the requested `tag`.
  sig { params(tag: Utils::Bottles::Tag, tab: T.nilable(Tab)).returns(T::Boolean) }
  def skip_relocation?(tag: Utils::Bottles.tag, tab: nil)
    spec = collector.specification_for(tag)
    spec&.cellar == ANY_SKIP_RELOCATION_CELLAR
  end

  sig { params(tag: Utils::Bottles::Tag, no_older_versions: T::Boolean).returns(T::Boolean) }
  def tag?(tag, no_older_versions: false)
    collector.tag?(tag, no_older_versions:)
  end

  # Checksum methods in the DSL's bottle block take
  # a Hash, which indicates the platform the checksum applies on.
  # Example bottle block syntax:
  # bottle do
  #  sha256 cellar: :any_skip_relocation, big_sur: "69489ae397e4645..."
  #  sha256 cellar: :any, monterey: "449de5ea35d0e94..."
  # end
  # The JSON API also passes `manifest_sha256:`, the SHA-256 of that bottle's
  # own GitHub Packages manifest, which is then fetched in place of the index.
  sig {
    params(
      # String keys are the removed `"69489ae397e4645..." => :big_sur` syntax, which raises `LegacyDSLError`.
      hash: T::Hash[T.any(Symbol, String), T.any(String, Symbol)], # rubocop:disable Homebrew/NoUnionHashKeys
    ).void
  }
  def sha256(hash)
    manifest_sha256 = hash[:manifest_sha256]

    # find new `sha256 big_sur: "69489ae397e4645..."` format
    tag, digest = hash.find do |key, value|
      next if key == :manifest_sha256

      # Don't use `odie` in this case. We want to be able to catch this exception
      # in runtime when getting committed version info in formula auditor
      raise LegacyDSLError.new(:sha256, hash) if key.is_a?(String) && key.match?(SHA256_REGEX) && value.is_a?(Symbol)

      key.is_a?(Symbol) && value.is_a?(String) && value.match?(SHA256_REGEX)
    end

    odie "Invalid sha256 hash: #{digest}" if !tag || !digest
    odie "`:any_shorter` requires a platform tag." if tag == :all && hash[:cellar] == ANY_SHORTER_CELLAR

    tag = Utils::Bottles::Tag.from_symbol(T.cast(tag, Symbol))

    cellar = hash[:cellar] || tag.default_cellar

    if manifest_sha256
      odie "Invalid manifest_sha256: #{manifest_sha256}" unless manifest_sha256.match?(SHA256_REGEX)

      manifest_checksum = Checksum.new(manifest_sha256.to_s)
    end
    collector.add(tag, checksum: Checksum.new(digest.to_s), cellar:, manifest_checksum:)
  end

  sig {
    params(tag: Utils::Bottles::Tag, no_older_versions: T::Boolean)
      .returns(T.nilable(Utils::Bottles::TagSpecification))
  }
  def tag_specification_for(tag, no_older_versions: false)
    collector.specification_for(tag, no_older_versions:)
  end

  sig { returns(T::Array[{ "tag" => Symbol, "digest" => Checksum, "cellar" => T.any(Symbol, String) }]) }
  def checksums
    tags = collector.tags.sort_by do |tag|
      arm64 = tag.arch == :arm64
      version = tag.to_macos_version
      # Give `arm64` bottles a higher priority so they are first.
      priority = arm64 ? 3 : 2
      "#{priority}.#{version}_#{tag}"
    rescue MacOSVersion::Error
      # Sort non-macOS tags below macOS tags, and arm64 tags before other tags.
      priority = arm64 ? 1 : 0
      "#{priority}.#{tag}"
    end
    tags.reverse.map do |tag|
      spec = collector.specification_for(tag)
      odie "Specification for tag #{tag} is nil" if spec.nil?
      {
        "tag"    => spec.tag.to_sym,
        "digest" => spec.checksum,
        "cellar" => spec.cellar,
      }
    end
  end
end

require "extend/os/bottle_specification"
