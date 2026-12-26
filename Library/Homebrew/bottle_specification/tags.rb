# typed: strict
# frozen_string_literal: true

class BottleSpecification
  sig { params(tag: Utils::Bottles::Tag).returns(T.any(Symbol, String)) }
  def tag_to_cellar(tag = Utils::Bottles.tag)
    spec = collector.specification_for(tag)
    if spec.present?
      spec.cellar
    else
      tag.default_cellar
    end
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
  sig { params(hash: T::Hash[T.any(Symbol, String), T.any(String, Symbol)]).void }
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
