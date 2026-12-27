# typed: strict
# frozen_string_literal: true

require "cxxstdlib"
require "options"
require "json"
require "development_tools"
require "cacheable"

# Rather than calling `new` directly, use one of the class methods like {Tab.create}.
class AbstractTab
  extend T::Generic
  extend Cacheable
  extend T::Helpers

  Cache = type_template { { fixed: T::Hash[T.any(Pathname, String), T.untyped] } }

  FILENAME = "INSTALL_RECEIPT.json"

  RuntimeDependencies = T.type_alias do
    T.nilable(T.any(T::Array[String], T::Array[T::Hash[String, T.untyped]], T::Hash[String, T.untyped],
                    T::Hash[Symbol, T.untyped]))
  end

  # Check whether the formula or cask was installed on request.
  #
  # @api internal
  sig { returns(T::Boolean) }
  attr_accessor :installed_on_request

  sig { returns(T.nilable(String)) }
  attr_accessor :homebrew_version

  sig { returns(T.nilable(Pathname)) }
  attr_accessor :tabfile

  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :loaded_from_api

  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :loaded_from_internal_api

  sig { returns(T.nilable(Integer)) }
  attr_accessor :time

  sig { returns(T.nilable(T.any(String, Symbol))) }
  attr_accessor :arch

  sig { returns(T::Hash[String, T.untyped]) }
  attr_accessor :source

  sig { returns(T.nilable(T::Hash[String, T.untyped])) }
  attr_accessor :built_on

  # Returns the formula or cask runtime dependencies.
  #
  # @api internal
  sig { returns(RuntimeDependencies) }
  attr_accessor :runtime_dependencies

  # Unrecognised attributes are ignored so that receipts written by other
  # Homebrew versions (e.g. the long-removed `installed_as_dependency`) still load.
  sig {
    params(homebrew_version:         T.nilable(String),
           tabfile:                  T.nilable(T.any(Pathname, String)),
           loaded_from_api:          T.nilable(T::Boolean),
           loaded_from_internal_api: T.nilable(T::Boolean),
           installed_on_request:     T.nilable(T::Boolean),
           time:                     T.nilable(Integer),
           arch:                     T.nilable(T.any(String, Symbol)),
           source:                   T.nilable(T::Hash[String, T.untyped]),
           built_on:                 T.nilable(T::Hash[String, T.untyped]),
           runtime_dependencies:     RuntimeDependencies,
           _unknown:                 T.anything).void
  }
  def initialize(homebrew_version: nil, tabfile: nil, loaded_from_api: nil, loaded_from_internal_api: nil,
                 installed_on_request: nil, time: nil, arch: nil, source: nil, built_on: nil,
                 runtime_dependencies: nil, **_unknown)
    resolved_installed_on_request = installed_on_request || false
    @installed_on_request = T.let(resolved_installed_on_request, T::Boolean)
    installed_on_request_present = !installed_on_request.nil?
    @installed_on_request_present = T.let(installed_on_request_present, T::Boolean)
    @homebrew_version = homebrew_version
    resolved_tabfile = Pathname(tabfile) unless tabfile.nil?
    @tabfile = T.let(resolved_tabfile, T.nilable(Pathname))
    @loaded_from_api = loaded_from_api
    @loaded_from_internal_api = loaded_from_internal_api
    @time = time
    @arch = arch
    source ||= {}
    @source = T.let(source, T::Hash[String, T.untyped])
    @built_on = built_on
    @runtime_dependencies = runtime_dependencies
  end

  # Instantiates a {Tab} for a new installation of a formula or cask.
  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.attached_class) }
  def self.create(formula_or_cask)
    new(
      homebrew_version:         HOMEBREW_VERSION,
      installed_on_request:     false,
      loaded_from_api:          formula_or_cask.loaded_from_api?,
      loaded_from_internal_api: formula_or_cask.loaded_from_internal_api?,
      time:                     Time.now.to_i,
      arch:                     Hardware::CPU.arch,
      source:                   {
        "tap"          => formula_or_cask.tap&.name,
        "tap_git_head" => formula_or_cask.tap_git_head,
      },
      built_on:                 DevelopmentTools.build_system_info,
    )
  end

  # Returns the {Tab} for a formula or cask install receipt at `path`.
  #
  # NOTE: Results are cached.
  sig { params(path: T.any(Pathname, String)).returns(T.attached_class) }
  def self.from_file(path)
    cache.fetch(path) do |p|
      content = File.read(p)
      return empty if content.blank?

      cache[p] = from_file_content(content, p)
    end
  end

  # Like {from_file}, but bypass the cache.
  sig { params(content: String, path: T.any(Pathname, String)).returns(T.attached_class) }
  def self.from_file_content(content, path)
    attributes = begin
      JSON.parse(content)
    rescue JSON::ParserError => e
      raise e, "Cannot parse #{path}: #{e}", e.backtrace
    end
    attributes["tabfile"] = path

    new(**attributes.transform_keys(&:to_sym))
  end

  sig { returns(T.attached_class) }
  def self.empty
    new(
      homebrew_version:         HOMEBREW_VERSION,
      loaded_from_api:          false,
      loaded_from_internal_api: false,
      time:                     nil,
      runtime_dependencies:     nil,
      arch:                     nil,
      source:                   {
        "path"         => nil,
        "tap"          => nil,
        "tap_git_head" => nil,
      },
      built_on:                 DevelopmentTools.build_system_info,
    )
  end

  sig { params(formula: Formula, declared_deps: T::Array[String]).returns(T::Hash[String, T.untyped]) }
  def self.formula_to_dep_hash(formula, declared_deps)
    {
      "full_name"             => formula.full_name,
      "version"               => formula.version.to_s,
      "revision"              => formula.revision,
      "bottle_rebuild"        => formula.bottle_for_tag(Utils::Bottles.tag)&.rebuild,
      "pkg_version"           => formula.pkg_version.to_s,
      "declared_directly"     => declared_deps.include?(formula.full_name),
      "compatibility_version" => formula.compatibility_version,
    }.compact
  end
  private_class_method :formula_to_dep_hash

  sig { returns(Version) }
  def parsed_homebrew_version
    homebrew_version = self.homebrew_version
    return Version::NULL if homebrew_version.nil?

    Version.new(homebrew_version)
  end

  sig { returns(T::Boolean) }
  def installed_on_request_present? = @installed_on_request_present

  # Whether the receipt records that this wasn't installed on request.
  sig { returns(T::Boolean) }
  def installed_as_dependency? = installed_on_request_present? && !installed_on_request

  sig { returns(T.nilable(Tap)) }
  def tap
    tap_name = source["tap"]
    Tap.fetch(tap_name) if tap_name
  end

  # The receipt's qualified name if it belongs to a different package, accounting for tap migrations.
  sig { params(package: T.any(Formula, Cask::Cask), installed_name: String).returns(T.nilable(String)) }
  def other_tap_name(package, installed_name)
    installed_tap = tap
    return if !installed_tap || !package.tap || installed_tap == package.tap

    qualified_name = "#{installed_tap}/#{installed_name}"
    resolved = case package
    when Formula
      # If the receipt's tap (e.g. untapped or deprecated) no longer provides the formula,
      # the keg belongs to homebrew/core's formula or, without one, to any formula of that name.
      owner = provided_formula(qualified_name)
      # Avoid tapping homebrew/core just to look there.
      if !owner && (!Homebrew::EnvConfig.no_install_from_api? || CoreTap.instance.installed?)
        owner = provided_formula("#{CoreTap.instance}/#{installed_name}")
      end
      return unless owner

      owner
    when Cask::Cask then Cask::CaskLoader.tap_cask_token_type(qualified_name, warn: false)
    end
    qualified_name if resolved&.first(2) != [Utils.name_or_token(package), package.tap]
  rescue Tap::InvalidNameError
    nil
  end

  sig { params(tap: T.nilable(T.any(Tap, String))).void }
  def tap=(tap)
    tap_name = tap.is_a?(Tap) ? tap.name : tap
    source["tap"] = tap_name
  end

  sig { void }
  def write
    tfile = tabfile
    raise "No tabfile to write to" unless tfile

    self.class.cache[tfile] = self
    tfile.atomic_write(to_json)
  end

  private

  # The current name and tap of a formula, if that tap provides it.
  sig { params(qualified_name: String).returns(T.nilable([String, Tap])) }
  def provided_formula(qualified_name)
    name_tap_type = Formulary.tap_formula_name_type(qualified_name, warn: false)
    return unless name_tap_type

    name, tap, = name_tap_type
    [name, tap] if Formulary.formula_in_tap?(name, tap)
  end
end
require "tab/tab"
