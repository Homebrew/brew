# typed: strict
# frozen_string_literal: true

require "utils/ruby"

require "json"
require "development_tools"
require "utils/curl"
require "utils/output"
require "vulns/identify"

# Rather than calling `new` directly, use one of the class methods like {SBOM.create}.
class SBOM
  include Utils::Output::Mixin

  FILENAME = "sbom.spdx.json"
  SCHEMA_FILE = T.let((HOMEBREW_LIBRARY_PATH/"data/schemas/sbom.json").freeze, Pathname)
  SPDXHash = T.type_alias { T::Hash[String, Object] }
  SPDXSymbolHash = T.type_alias { T::Hash[Symbol, Object] }

  class Source < T::Struct
    const :path, String
    const :tap_name, T.nilable(String)
    const :tap_git_head, T.nilable(String)
    const :spec, Symbol
    const :patches, T::Array[T.any(EmbeddedPatch, ExternalPatch)]
    const :bottle, T::Hash[String, Object]
    const :version, T.nilable(Version)
    const :url, T.nilable(String)
    const :checksum, T.nilable(Checksum)
  end

  # Instantiates a {SBOM} for a new installation of a formula.
  sig { params(formula: Formula, tab: Tab).returns(T.attached_class) }
  def self.create(formula, tab)
    active_spec = formula.active_spec
    active_spec_sym = formula.active_spec_sym

    new(
      name:                 formula.name,
      spdxfile:             SBOM.spdxfile(formula),
      source_modified_time: tab.source_modified_time.to_i,
      compiler:             tab.compiler,
      stdlib:               tab.stdlib,
      runtime_dependencies: SBOM.runtime_deps_hash(T.cast(Array(tab.runtime_dependencies),
                                                          T::Array[T::Hash[String, Object]])),
      license:              SPDX.license_expression_to_string(formula.license),
      built_on:             DevelopmentTools.build_system_info,
      source:               Source.new(
        path:         formula.specified_path.to_s,
        tap_name:     formula.tap&.name,
        # We can only get `tap_git_head` if the tap is installed locally
        tap_git_head: (formula.tap!.git_head if formula.tap&.installed?),
        spec:         active_spec_sym,
        patches:      active_spec.patches,
        bottle:       formula.bottle_hash,
        version:      active_spec.version,
        url:          active_spec.url,
        checksum:     active_spec.checksum,
      ),
    )
  end

  sig { params(formula: Formula).returns(Pathname) }
  def self.spdxfile(formula)
    formula.prefix/FILENAME
  end

  sig { params(deps: T::Array[T::Hash[String, Object]]).returns(T::Array[T::Hash[String, Object]]) }
  def self.runtime_deps_hash(deps)
    deps.map do |dep|
      full_name = dep.fetch("full_name").to_s
      dep_formula = Formula[full_name]
      {
        "full_name"           => full_name,
        "pkg_version"         => dep.fetch("pkg_version"),
        "name"                => dep_formula.name,
        "license"             => SPDX.license_expression_to_string(dep_formula.license),
        "bottle"              => dep_formula.bottle_hash,
        "formula_pkg_version" => dep_formula.pkg_version.to_s,
      }
    end
  end

  sig { params(formula: Formula).returns(T::Boolean) }
  def self.exist?(formula)
    spdxfile(formula).exist?
  end

  sig { returns(T::Hash[String, T.anything]) }
  def self.schema
    @schema ||= T.let(JSON.parse(SCHEMA_FILE.read, freeze: true), T.nilable(T::Hash[String, Object]))
  end

  sig { params(data: T.nilable(T::Hash[Symbol, T.anything]), bottling: T::Boolean).returns(T::Array[String]) }
  def schema_validation_errors(data = nil, bottling: false)
    unless Utils::Ruby.require? "json_schemer"
      error_message = "Need json_schemer to validate SBOM, run `brew install-bundler-gems --add-groups=bottle`!"
      odie error_message if ENV["HOMEBREW_ENFORCE_SBOM"]
      return []
    end

    schemer = JSONSchemer.schema(SBOM.schema)

    schemer.validate(data || to_spdx_sbom(bottling:)).map { |error| error["error"] }
  end

  sig { params(data: T.nilable(T::Hash[Symbol, T.anything]), bottling: T::Boolean).returns(T::Boolean) }
  def valid?(data = nil, bottling: false)
    validation_errors = schema_validation_errors(data, bottling:)
    return true if validation_errors.empty?

    opoo "SBOM validation errors:"
    validation_errors.each { |error| $stderr.puts error }

    odie "Failed to validate SBOM against JSON schema!" if ENV["HOMEBREW_ENFORCE_SBOM"]

    false
  end

  sig { params(validate: T::Boolean, bottling: T::Boolean).void }
  def write(validate: true, bottling: false)
    # If this is a new installation, the cache of installed formulae
    # will no longer be valid.
    Formula.clear_cache unless spdxfile.exist?

    spdx_sbom = to_spdx_sbom(bottling:)

    if validate && !valid?(spdx_sbom, bottling:)
      opoo "SBOM is not valid, not writing to disk."
      return
    end

    spdxfile.atomic_write(JSON.pretty_generate(spdx_sbom))
  end

  private

  sig { returns(String) }
  attr_reader :name

  sig { returns(T.nilable(T.any(String, Symbol))) }
  attr_reader :stdlib

  sig { returns(Source) }
  attr_reader :source

  sig { returns(T::Hash[String, T.nilable(String)]) }
  attr_reader :built_on

  sig { returns(T.nilable(String)) }
  attr_reader :license

  sig { returns(Pathname) }
  attr_accessor :spdxfile

  sig {
    params(
      name:                 String,
      spdxfile:             Pathname,
      source_modified_time: Integer,
      compiler:             T.any(String, Symbol),
      stdlib:               T.nilable(T.any(String, Symbol)),
      runtime_dependencies: T::Array[T::Hash[String, Object]],
      license:              T.nilable(String),
      built_on:             T::Hash[String, T.nilable(String)],
      source:               Source,
    ).void
  }
  def initialize(name:, spdxfile:, source_modified_time:, compiler:, stdlib:, runtime_dependencies:,
                 license:, built_on:, source:)
    @name = name
    @spdxfile = spdxfile
    @source_modified_time = source_modified_time
    @compiler = compiler
    @stdlib = stdlib
    @runtime_dependencies = runtime_dependencies
    @license = license
    @built_on = built_on
    @source = source
  end
end

require_relative "sbom/spdx"
require_relative "sbom/supplement"
require_relative "sbom/packages"
