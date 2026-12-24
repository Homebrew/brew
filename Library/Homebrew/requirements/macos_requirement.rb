# typed: strict
# frozen_string_literal: true

require "requirement"
require "utils/output"

# A requirement on macOS.
class MacOSRequirement < Requirement
  extend Utils::Output::Mixin

  Cache = type_template { { fixed: T::Hash[String, T.untyped] } }

  fatal true

  sig { returns(String) }
  attr_reader :comparator

  sig { returns(T.nilable(T.any(MacOSVersion, T::Array[MacOSVersion]))) }
  attr_reader :version

  # Keep both arrays so we can keep the deprecation/disabling code the same.
  # Treat these like odeprecated/odisabled in terms of deprecation/disabling.
  DISABLED_MACOS_VERSIONS = [
    :catalina,
    :mojave,
    :high_sierra,
    :sierra,
    :el_capitan,
  ].freeze
  DEPRECATED_MACOS_VERSIONS = T.let([].freeze, T::Array[Symbol])

  sig { params(tags: T.untyped, comparator: String).void }
  def initialize(tags = [], comparator: ">=")
    version = begin
      if comparator == "==" && tags.first.respond_to?(:map)
        tags.first.map { |s| MacOSVersion.from_symbol(s) }
      else
        MacOSVersion.from_symbol(tags.first) unless tags.empty?
      end
    rescue MacOSVersion::Error => e
      if DISABLED_MACOS_VERSIONS.include?(e.version)
        # This odisabled should stick around indefinitely.
        odisabled "`depends_on macos: :#{e.version}`"
      elsif DEPRECATED_MACOS_VERSIONS.include?(e.version)
        # This odeprecated should stick around indefinitely.
        odeprecated "`depends_on macos: :#{e.version}`"
      else
        raise
      end

      # Array of versions: remove the bad ones and try again.
      if tags.first.respond_to?(:reject)
        tags = [tags.first.reject { |s| s == e.version }, tags[1..]]
        retry
      end

      # Otherwise fallback to the oldest allowed if comparator is >=.
      MacOSVersion.new(HOMEBREW_MACOS_OLDEST_ALLOWED) if comparator == ">="
    end
    @version = T.let(version, T.nilable(T.any(MacOSVersion, T::Array[MacOSVersion])))

    @comparator = comparator
    super(tags.drop(1))
  end

  satisfy(build_env: false) do
    T.bind(self, MacOSRequirement)
    macos_version_satisfied?
  end

  sig { override.params(type: Symbol).returns(String) }
  def message(type: :formula)
    for_cask = type == :cask
    subject = for_cask ? "This cask" : "This formula"
    "#{subject} requires macOS."
  end

  sig { override.params(other: T.untyped).returns(T::Boolean) }
  def ==(other)
    super && comparator == other.comparator && version == other.version
  end
  alias eql? ==

  sig { override.returns(Integer) }
  def hash
    [super, comparator, version].hash
  end

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}: version#{@comparator}#{@version.to_s.inspect} #{tags.inspect}>"
  end

  sig { returns(String) }
  def display_s
    if version_specified?
      version = @version
      version = version.join(" / ") if version.is_a?(Array)
      "macOS #{@comparator} #{version}"
    else
      "macOS"
    end
  end

  sig { returns(T::Hash[String, T::Array[String]]) }
  def to_h
    return {} unless version_specified?

    comp = @comparator.to_s
    return { comp => @version.map(&:to_s) } if @version.is_a?(Array)

    { comp => [@version.to_s] }
  end

  sig { params(options: T.untyped).returns(String) }
  def to_json(options)
    to_h.to_json(options)
  end
end

require_relative "macos_requirement/versions"

require "extend/os/requirements/macos_requirement"
