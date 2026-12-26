# typed: strict

# A `Pathname` never equals a `String`, so reject the comparison.
# Sorbet's core RBI accepts any object.
class Pathname
  sig { params(other: T.nilable(T.any(Pathname, Symbol))).returns(T::Boolean) }
  def ==(other); end

  sig { params(other: T.nilable(T.any(Pathname, Symbol))).returns(T::Boolean) }
  def !=(other); end

  sig { params(other: T.nilable(T.any(Pathname, Symbol))).returns(T::Boolean) }
  def ===(other); end

  sig { params(other: T.nilable(T.any(Pathname, Symbol))).returns(T::Boolean) }
  def eql?(other); end
end
