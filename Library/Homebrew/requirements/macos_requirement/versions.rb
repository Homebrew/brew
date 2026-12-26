# typed: strict
# frozen_string_literal: true

class MacOSRequirement
  sig { params(args: T::Array[T.any(String, Symbol)], comparator: String).returns(MacOSRequirement) }
  def self.parse(args, comparator:)
    first_arg = args.first
    first_arg_s = first_arg&.to_s

    if first_arg == :any
      new
    elsif args.count > 1
      new([args], comparator: "==")
    elsif first_arg.is_a?(Symbol) &&
          (MacOSVersion::SYMBOLS.key?(first_arg) ||
           DISABLED_MACOS_VERSIONS.include?(first_arg) ||
           DEPRECATED_MACOS_VERSIONS.include?(first_arg))
      new([first_arg], comparator:)
    elsif (md = /^\s*(?<comparator><|>|[=<>]=)\s*:(?<version>\S+)\s*$/.match(first_arg_s)) &&
          (comparator = md[:comparator]) && (version = md[:version])
      replacement = if comparator == "<="
        "`depends_on maximum_macos: :#{version}`"
      elsif comparator == ">="
        "`depends_on macos: :#{version}`"
      end
      odeprecated "string comparison format for `depends_on macos:`", replacement
      new([version.to_sym], comparator:)
    elsif (md = /^\s*(?<comparator><|>|[=<>]=)\s*(?<version>\S+)\s*$/.match(first_arg_s)) &&
          (comparator = md[:comparator])
      odeprecated "string comparison format for `depends_on macos:`"
      new([md[:version]], comparator:)
    else
      odeprecated "strict symbol format for `depends_on macos:`"
      new([first_arg], comparator: "==")
    end
  end

  sig { returns(T::Boolean) }
  def version_specified?
    @version.present?
  end

  sig { returns(T::Boolean) }
  def macos_version_satisfied? = false

  sig { returns(T.nilable(MacOSVersion)) }
  def minimum_version
    return MacOSVersion.new(HOMEBREW_MACOS_OLDEST_ALLOWED) if @comparator == "<=" || !version_specified?

    version = @version
    return version.min if version.is_a?(Array)

    version
  end

  sig { returns(T.nilable(MacOSVersion)) }
  def maximum_version
    return MacOSVersion.new(HOMEBREW_MACOS_NEWEST_UNSUPPORTED) if @comparator == ">=" || !version_specified?

    version = @version
    return version.max if version.is_a?(Array)

    version
  end

  sig { params(other: MacOSVersion).returns(T::Boolean) }
  def allows?(other)
    return true unless version_specified?

    version = @version
    case @comparator
    when ">=" then other >= T.cast(version, MacOSVersion)
    when "<=" then other <= T.cast(version, MacOSVersion)
    else
      return version.include?(other) if version.is_a?(Array)

      version == other
    end
  end

  sig { override.params(bottle_tag: Utils::Bottles::Tag).returns(T::Boolean) }
  def platform_supported?(bottle_tag)
    return allows?(bottle_tag.to_macos_version) if bottle_tag.macos?

    # A macOS version too new to be known can't be ruled out.
    bottle_tag.system == :dunno
  end
end
