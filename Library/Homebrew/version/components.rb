# typed: strict
# frozen_string_literal: true

class Version
  # The major version.
  #
  # @api public
  sig { returns(T.nilable(Token)) }
  def major
    return NULL_TOKEN if null?

    tokens.first
  end

  # The minor version.
  #
  # @api public
  sig { returns(T.nilable(Token)) }
  def minor
    return NULL_TOKEN if null?

    tokens.second
  end

  # The patch version.
  #
  # @api public
  sig { returns(T.nilable(Token)) }
  def patch
    return NULL_TOKEN if null?

    tokens.third
  end

  # The major and minor version.
  #
  # @api public
  sig { returns(T.self_type) }
  def major_minor
    return self if null?

    major_minor = tokens.first(2)
    if major_minor.empty?
      NULL
    else
      self.class.new(major_minor.join("."))
    end
  end

  # The major, minor and patch version.
  #
  # @api public
  sig { returns(T.self_type) }
  def major_minor_patch
    return self if null?

    major_minor_patch = tokens.first(3)
    if major_minor_patch.empty?
      NULL
    else
      self.class.new(major_minor_patch.join("."))
    end
  end

  # Convert the version to a floating-point number.
  #
  # @api public
  sig { returns(Float) }
  def to_f
    return Float::NAN if null?

    version.to_f
  end

  # Convert the version to an integer.
  #
  # @api public
  sig { returns(Integer) }
  def to_i
    version.to_i
  end

  # The implicit string conversion of this {Version}, for use where
  # a {String} is expected. Raises {NoMethodError} if this is a {NULL} version.
  #
  # @api public
  sig { returns(String) }
  def to_str
    version = self.version
    raise NoMethodError, "undefined method `to_str` for #{self.class}:NULL" if version.nil?

    version
  end

  # The string representation of this {Version}.
  #
  # @api public
  sig { returns(String) }
  def to_s = version.to_s

  sig { params(options: T.untyped).returns(String) }
  def to_json(*options) = version.to_json(*options)

  sig { params(method: T.any(Symbol, String), include_all: T::Boolean).returns(T::Boolean) }
  def respond_to?(method, include_all = false)
    return !null? if ["to_str", :to_str].include?(method)

    super
  end

  sig { returns(String) }
  def inspect
    return "#<Version::NULL>" if null?

    "#<Version #{self}>"
  end
end
