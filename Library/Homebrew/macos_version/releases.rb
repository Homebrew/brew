# typed: strong
# frozen_string_literal: true

class MacOSVersion
  sig { returns(String) }
  def release_version
    version = strip_patch.to_s
    RELEASE_ALIASES.fetch(version, version)
  end

  sig { returns(T.nilable(String)) }
  def release_name
    symbol = RELEASES.key(release_version)
    return if symbol.nil?

    symbol.to_s.split("_").map(&:capitalize).join(" ")
  end

  sig { returns(Symbol) }
  def to_sym
    return @sym if @sym

    # Compatibility aliases are display-only and must not become supported bottle tags.
    sym = SYMBOLS.invert.fetch(strip_patch.to_s, :dunno)

    @sym = sym unless frozen?

    sym
  end

  sig { returns(String) }
  def pretty_name
    return @pretty_name if @pretty_name

    pretty_name = (release_name || "Dunno").freeze

    @pretty_name = pretty_name unless frozen?

    pretty_name
  end

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}: #{to_s.inspect}>"
  end

  sig { returns(T::Boolean) }
  def outdated_release?
    self < HOMEBREW_MACOS_OLDEST_SUPPORTED
  end

  sig { returns(T::Boolean) }
  def prerelease?
    self >= HOMEBREW_MACOS_NEWEST_UNSUPPORTED
  end

  sig { returns(T::Boolean) }
  def unsupported_release?
    outdated_release? || prerelease?
  end

  sig { returns(T::Boolean) }
  def requires_nehalem_cpu?
    return false if null?

    require "hardware"

    return Hardware.oldest_cpu(self) == :nehalem if Hardware::CPU.intel?

    raise ArgumentError, "Unexpected architecture: #{Hardware::CPU.arch}. This only works with Intel architecture."
  end
  # https://en.wikipedia.org/wiki/Nehalem_(microarchitecture)
  alias requires_sse4? requires_nehalem_cpu?
  alias requires_sse41? requires_nehalem_cpu?
  alias requires_sse42? requires_nehalem_cpu?
  alias requires_popcnt? requires_nehalem_cpu?
end
