# typed: strict
# frozen_string_literal: true

class Version
  sig { params(comparator: String, other: Version).returns(T::Boolean) }
  def compare(comparator, other)
    case comparator
    when ">=" then self >= other
    when ">" then self > other
    when "<" then self < other
    when "<=" then self <= other
    when "==" then self == other
    when "!=" then self != other
    else raise ArgumentError, "Unknown comparator: #{comparator}"
    end
  end

  sig { params(other: T.untyped).returns(T.nilable(Integer)) }
  def <=>(other)
    other = case other
    when String
      if other.blank?
        # Cannot compare `NULL` to empty string.
        return if null?

        return 1
      end

      # Needed to retain API compatibility with older string comparisons for compiler versions, etc.
      Version.new(other)
    when Integer
      # Used by the `*_build_version` comparisons, which formerly returned an integer.
      Version.new(other.to_s)
    when Token
      if other.null?
        # Cannot compare `NULL` to `NULL`.
        return if null?

        return 1
      end

      Version.new(other.to_s)
    when Version
      other
    when nil
      return 1
    else
      return
    end

    compare_version(other)
  end

  sig { params(other: Version).returns(T.nilable(Integer)) }
  def compare_version(other)
    if other.null?
      # Cannot compare `NULL` to `NULL`.
      return if null?

      return 1
    end
    return -1 if null?

    return 0 if version == other.version
    return 1 if head? && !other.head?
    return -1 if !head? && other.head?
    return 0 if head? && other.head?

    ltokens = tokens(for_comparison: true)
    rtokens = other.tokens(for_comparison: true)
    max = max(ltokens.length, rtokens.length)
    l = r = 0

    while l < max || r < max
      a = ltokens[l] || NULL_TOKEN
      b = rtokens[r] || NULL_TOKEN

      if a == b
        l += 1
        r += 1
        next
      elsif a.numeric? && !b.numeric?
        return 1 if a > NULL_TOKEN

        l += 1
      elsif !a.numeric? && b.numeric?
        return -1 if b > NULL_TOKEN

        r += 1
      else
        return a <=> b
      end
    end

    0
  end
  private :compare_version

  sig { override.params(other: T.anything).returns(T::Boolean) }
  def ==(other)
    # Makes sure that the same instance of Version::NULL
    # will never equal itself; normally Comparable#==
    # will return true for this regardless of the return
    # value of #<=>
    return false if null?

    super
  end

  sig { override.params(other: BasicObject).returns(T::Boolean) }
  def eql?(other)
    case other
    when Version then compare_version(other)&.zero? || false
    else false
    end
  end

  sig { returns(Integer) }
  def hash
    return "HEAD".hash if head?

    # Comparison ignores trailing zeroes in each run of numeric tokens.
    tokens(for_comparison: true).slice_before { |token| !token.numeric? }.flat_map do |run|
      run.pop while run.last == NULL_TOKEN
      run.map { |token| token.is_a?(CompositeToken) ? [token.class, token.rev] : token.value }
    end.hash
  end
end
