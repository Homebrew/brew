# typed: strict
# frozen_string_literal: true

# A package version change as listed in install and upgrade summaries.
class VersionChange < T::Struct
  const :name, String
  const :old_version, T.nilable(String), default: nil
  const :new_version, String
  # The download size, e.g. `2.4MB`.
  const :size, T.nilable(String), default: nil
  # Whether the package is built from source rather than poured from a bottle.
  const :from_source, T::Boolean, default: false

  # What a summary shows after the versions: `from source` or the download size.
  sig { returns(T.nilable(String)) }
  def detail = from_source ? "from source" : size

  sig { params(other: BasicObject).returns(T::Boolean) }
  def ==(other)
    case other
    when VersionChange then values == other.values
    else false
    end
  end
  alias eql? ==

  sig { returns(Integer) }
  def hash = values.hash

  protected

  sig { returns(T::Array[T.nilable(T.any(String, T::Boolean))]) }
  def values = [name, old_version, new_version, size, from_source]
end
