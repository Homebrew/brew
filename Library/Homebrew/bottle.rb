# typed: strict
# frozen_string_literal: true

require "mktemp"
require "utils/interrupts"

autoload :UnpackStrategy, "unpack_strategy"

class Bottle
  include Downloadable

  class Filename
    sig { returns(String) }
    attr_reader :name, :tag

    sig { returns(PkgVersion) }
    attr_reader :version

    sig { returns(Integer) }
    attr_reader :rebuild

    sig { params(formula: Formula, tag: Utils::Bottles::Tag, rebuild: Integer).returns(T.attached_class) }
    def self.create(formula, tag, rebuild)
      new(formula.name, formula.pkg_version, tag, rebuild)
    end

    sig { params(name: String, version: PkgVersion, tag: Utils::Bottles::Tag, rebuild: Integer).void }
    def initialize(name, version, tag, rebuild)
      @name = T.let(File.basename(name), String)

      raise ArgumentError, "Invalid bottle name" unless Utils.safe_filename?(@name)
      raise ArgumentError, "Invalid bottle version" unless Utils.safe_filename?(version.to_s)

      @version = version
      @tag = T.let(tag.to_unstandardized_sym.to_s, String)
      @rebuild = rebuild
    end

    sig { returns(String) }
    def to_str
      "#{name}--#{version}#{extname}"
    end

    sig { returns(String) }
    def to_s = to_str

    sig { returns(String) }
    def json
      "#{name}--#{version}.#{tag}.bottle.json"
    end

    sig { returns(String) }
    def url_encode
      ERB::Util.url_encode("#{name}-#{version}#{extname}")
    end

    sig { returns(String) }
    def github_packages
      "#{name}--#{version}#{extname}"
    end

    sig { returns(String) }
    def extname
      s = rebuild.positive? ? ".#{rebuild}" : ""
      ".#{tag}.bottle#{s}.tar.gz"
    end
  end

  extend Forwardable

  sig { returns(String) }
  attr_reader :name

  sig { returns(Resource) }
  attr_reader :resource

  sig { returns(Utils::Bottles::Tag) }
  attr_reader :tag

  sig { returns(T.any(String, Symbol)) }
  attr_reader :cellar

  sig { returns(Integer) }
  attr_reader :rebuild

  delegate [:url, :checksum, :verify_download_integrity, :cached_download, :downloader] => :resource

  sig {
    params(
      formula:     T.nilable(Formula),
      spec:        BottleSpecification,
      tag:         T.nilable(Utils::Bottles::Tag),
      name:        T.nilable(String),
      pkg_version: T.nilable(PkgVersion),
    ).void
  }
  def initialize(formula, spec, tag = nil, name: nil, pkg_version: nil)
    super()

    resource_name = T.let(nil, T.nilable(String))
    if formula
      name = formula.name
      pkg_version = formula.pkg_version
    else
      raise ArgumentError, "Bottle name is required" if name.nil?
      raise ArgumentError, "Bottle version is required" if pkg_version.nil?

      resource_name = name
    end

    @name = T.let(name, String)
    @pkg_version = T.let(pkg_version, PkgVersion)
    @resource = T.let(Resource.new(resource_name), Resource)
    @resource.owner = formula if formula
    @spec = spec

    tag_spec = spec.tag_specification_for(Utils::Bottles.tag(tag))

    odie "#{@name} tag specification for tag #{tag} is nil" if tag_spec.nil?

    @tag = T.let(tag_spec.tag, Utils::Bottles::Tag)
    @cellar = T.let(tag_spec.cellar, T.any(String, Symbol))
    @rebuild = T.let(spec.rebuild, Integer)

    @resource.version(@pkg_version.to_s)
    @resource.checksum = tag_spec.checksum
    @manifest_checksum = T.let(tag_spec.manifest_checksum, T.nilable(Checksum))
    @github_packages_manifest_resource = T.let(nil, T.nilable(Resource::BottleManifest))
    @github_packages_platform_manifest_resource = T.let(nil, T.nilable(Resource::BottleManifest))

    @fetch_tab_retried = T.let(false, T::Boolean)

    root_url(spec.root_url, spec.root_url_specs)
  end

  sig { returns(T::Boolean) }
  def compatible_locations?
    return true if compatible_locations_from_tab?

    fetch_tab(quiet: true)
    compatible_locations_from_tab?
  rescue DownloadError, Resource::BottleManifest::Error
    false
  end

  sig { returns(T.any(Symbol, String)) }
  def built_cellar
    tab = tab_attributes
    if tab["padded_prefix"] == true && (built_prefix = tab["built_prefix"])
      "#{built_prefix}/Cellar"
    else
      @spec.tag_to_cellar(@tag)
    end
  end

  # Does the bottle need to be relocated?
  sig { returns(T::Boolean) }
  def skip_relocation?
    attrs = tab_attributes
    tab = Tab.new(**attrs.transform_keys(&:to_sym)) unless attrs.empty?
    @spec.skip_relocation?(tag: @tag, tab:)
  end

  sig { returns(Filename) }
  def filename = Filename.new(@name, @pkg_version, @tag, @spec.rebuild)
end

require_relative "bottle/download"
require_relative "bottle/staging"
require_relative "bottle/metadata"
