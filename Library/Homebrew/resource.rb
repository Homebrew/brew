# typed: strict
# frozen_string_literal: true

require "downloadable"
require "formula_creator"
require "mktemp"
require "livecheck/dsl"
require "on_system"
require "utils/output"

# Resource is the fundamental representation of an external resource. The
# primary formula download, along with other declared resources, are instances
# of this class.
class Resource
  include Downloadable
  include FileUtils
  include Livecheck::DSL
  include OnSystem::MacOSAndLinux
  include Utils::Output::Mixin

  Owner = T.type_alias { T.any(::Formula, Resource, SoftwareSpec, Homebrew::FormulaCreator) }

  sig { returns(T.nilable(Time)) }
  attr_reader :source_modified_time

  sig { returns(T::Array[T.any(EmbeddedPatch, ExternalPatch)]) }
  attr_reader :patches

  sig { returns(T.nilable(Owner)) }
  attr_reader :owner

  sig { params(checksum: T.nilable(Checksum)).returns(T.nilable(Checksum)) }
  attr_writer :checksum

  sig { override.returns(T::Class[AbstractDownloadStrategy]) }
  def download_strategy
    @download_strategy || super
  end

  sig { params(download_strategy: T.nilable(T::Class[AbstractDownloadStrategy])).void }
  attr_writer :download_strategy

  sig { params(name: String).returns(String) }
  attr_writer :name

  sig { params(name: T.nilable(String), test: T::Boolean, block: T.nilable(T.proc.bind(Resource).void)).void }
  def initialize(name = nil, test: false, &block)
    super()
    # Generally ensure this is synced with `initialize_dup` and `freeze`
    # (excluding simple objects like integers & booleans, weak refs like `owner` or permafrozen objects)
    @name = name
    @test = test
    @source_modified_time = T.let(nil, T.nilable(Time))
    @patches = T.let([], T::Array[T.any(EmbeddedPatch, ExternalPatch)])
    @owner = T.let(nil, T.nilable(Owner))
    @livecheck = T.let(Livecheck.new(self), Livecheck)
    @insecure = T.let(false, T::Boolean)
    instance_eval(&block) if block
  end

  # The main download of a formula or bottle has no name of its own, so it uses its owner's.
  sig { returns(String) }
  def name
    @name || owner&.name || raise("Resource name and owner name are both nil")
  end

  # Whether this resource is only needed for formula tests.
  #
  # @api public
  sig { returns(T::Boolean) }
  def test? = @test

  sig { override.params(other: T.any(Resource, Downloadable)).void }
  def initialize_dup(other)
    super
    @name = @name.dup
    @patches = @patches.dup
    @livecheck = @livecheck.dup
  end

  sig { override.returns(T.self_type) }
  def freeze
    @name.freeze
    @patches.freeze
    @livecheck.freeze
    super
  end

  sig { params(owner: T.nilable(Owner)).void }
  def owner=(owner)
    @owner = T.let(owner, T.nilable(Owner))
    patches.each { |p| p.owner = owner }
  end

  Partial = Struct.new(:resource, :files)

  sig { params(files: T.untyped).returns(Partial) }
  def files(*files)
    Partial.new(self, files)
  end

  # {Livecheck} can be used to check for newer versions of the software.
  # This method evaluates the DSL specified in the `livecheck` block of the
  # {Resource} (if it exists) and sets the instance variables of a {Livecheck}
  # object accordingly. This is used by `brew livecheck` to check for newer
  # versions of the software.
  #
  # ### Example
  #
  # ```ruby
  # livecheck do
  #   url "https://example.com/foo/releases"
  #   regex /foo-(\d+(?:\.\d+)+)\.tar/
  # end
  # ```
  sig { params(block: T.nilable(T.proc.bind(Livecheck).void)).returns(Livecheck) }
  def livecheck(&block) = configure_livecheck(@livecheck, &block)

  sig {
    params(
      strip: T.any(Symbol, String),
      src:   T.nilable(T.any(Symbol, String)),
      block: T.nilable(T.proc.bind(Resource::Patch).void),
    ).returns(T::Array[T.any(EmbeddedPatch, ExternalPatch)])
  }
  def patch(strip = :p1, src = nil, &block)
    p = ::Patch.create(strip, src, &block)
    patches << p
  end

  sig { returns(T.nilable(T.any(T::Class[AbstractDownloadStrategy], Symbol))) }
  def using
    @url&.using
  end

  sig { returns(T::Hash[Symbol, T.untyped]) }
  def specs
    @url&.specs || {}.freeze
  end

  # A local resource that doesn't need to be downloaded.
  class Local < Resource
    sig { params(path: String).void }
    def initialize(path)
      super(File.basename(path))
      downloader = LocalBottleDownloadStrategy.new(Pathname(path))
      @downloader = T.let(downloader, LocalBottleDownloadStrategy)
    end
  end

  # A resource for a formula.
  class Formula < Resource
    sig { override.returns(String) }
    def download_queue_type = "Formula"

    sig { override.returns(String) }
    def download_queue_name = "#{owner&.name} (#{version})"
  end

  # A resource for a bottle manifest.
  class BottleManifest < Resource
    class Error < RuntimeError; end

    sig { returns(Bottle) }
    attr_reader :bottle

    sig { params(manifest_annotations: T.nilable(T::Hash[String, String])).void }
    attr_writer :manifest_annotations

    sig { params(bottle: Bottle).void }
    def initialize(bottle)
      super("#{bottle.name}_bottle_manifest")
      @bottle = bottle
      @manifest_annotations = T.let(nil, T.nilable(T::Hash[String, String]))
    end

    sig { override.void }
    def clear_cache
      super
      @manifest_annotations = nil
    end

    sig { override.params(filename: Pathname).void }
    def verify_download_integrity(filename)
      # Only a manifest fetched by digest has a checksum. Without one we can
      # at least try parsing it.
      super if checksum
      tab
    end

    sig { override.returns(T::Boolean) }
    def downloaded_and_valid?
      return false unless downloaded?

      with_context(quiet: true) { verify_download_integrity(cached_download) }
      true
    rescue Error, ChecksumMismatchError
      clear_cache
      false
    end

    # The name an index gives the manifest of this bottle's build for a tag.
    sig { params(tag: T.any(String, Symbol, Utils::Bottles::Tag)).returns(String) }
    def image_ref(tag)
      version = bottle.resource.version
      raise "Version is nil" if version.nil?

      GitHubPackages.version_rebuild(version, bottle.rebuild, tag.to_s)
    end

    # The SHA-256 of each bottle's own manifest in a downloaded index, keyed
    # by that manifest's name and the SHA-256 of its bottle. Bottles for
    # several tags can share a SHA-256 but a client accepts only the manifest
    # named for its own tag.
    sig { returns(T::Hash[[String, String], String]) }
    def platform_manifest_sha256s
      JSON.parse(cached_manifest).fetch("manifests").to_h do |manifest|
        [manifest.fetch("annotations").fetch_values("org.opencontainers.image.ref.name", "sh.brew.bottle.digest"),
         manifest.fetch("digest").delete_prefix("sha256:")]
      end
    end

    sig { override.returns(String) }
    def download_queue_type = "Bottle Manifest"

    sig { override.returns(String) }
    def download_queue_name = "#{bottle.name} (#{bottle.resource.version})"

    private

    # The cache is not trusted, so a manifest fetched by digest is checked
    # whenever it is read, and the bytes checked are the bytes parsed.
    sig { returns(String) }
    def cached_manifest
      manifest = cached_download.read
      if (expected = checksum) && expected != (actual = Checksum.new(Digest::SHA256.hexdigest(manifest)))
        raise ChecksumMismatchError.new(cached_download, expected, actual)
      end

      manifest
    end
  end

  require_relative "resource/annotations"

  # A resource containing a patch.
  class Patch < Resource
    sig { returns(T::Array[T.any(String, Pathname)]) }
    attr_reader :patch_files

    sig { params(block: T.nilable(T.proc.bind(Resource::Patch).void)).void }
    def initialize(&block)
      @patch_files = T.let([], T::Array[T.any(String, Pathname)])
      @directory = T.let(nil, T.nilable(T.any(String, Pathname)))
      @file = T.let(nil, T.nilable(T.any(String, Pathname)))
      @resolves = T.let([], T::Array[String])
      @type = T.let(nil, T.nilable(Symbol))
      super "patch", &block
    end

    sig { params(paths: T.any(String, Pathname, T::Array[T.any(String, Pathname)])).void }
    def apply(*paths)
      @patch_files.concat(paths.flatten)
      @patch_files.uniq!
    end

    sig { params(cves: String).returns(T::Array[String]) }
    def resolves(*cves)
      return @resolves if cves.empty?

      @resolves.concat(cves).uniq!
      @resolves
    end

    sig { params(val: T.nilable(Symbol)).returns(T.nilable(Symbol)) }
    def type(val = nil)
      return @type if val.nil?

      unless ::Patch::TYPES.key?(val)
        patch_types = ::Patch::TYPES.keys.map(&:inspect).join(", ")
        raise ArgumentError, "Patch type must be one of: #{patch_types}"
      end

      @type = val
    end

    sig { params(val: T.nilable(T.any(String, Pathname))).returns(T.nilable(T.any(String, Pathname))) }
    def directory(val = nil)
      return @directory if val.nil?

      @directory = val
    end

    sig { params(val: T.nilable(T.any(String, Pathname))).returns(T.nilable(T.any(String, Pathname))) }
    def file(val = nil)
      return @file if val.nil?

      path_string = val.to_s
      unless LocalPatch.valid_path?(path_string)
        raise ArgumentError, "Patch file must be a relative path within the repository."
      end

      @file = val
    end

    sig { override.returns(String) }
    def download_queue_type = "Patch"

    sig { override.returns(String) }
    def download_queue_name
      if (last_url_component = url.to_s.split("/").last)
        return last_url_component
      end

      super
    end
  end
end

require_relative "resource/staging"
require_relative "resource/download"
require "resource/resource_stage_context"
