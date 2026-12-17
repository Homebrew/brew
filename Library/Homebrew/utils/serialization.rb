# typed: strict
# frozen_string_literal: true

module Utils
  # Converts a string starting with `:` to a symbol, otherwise returns the
  # string itself.
  #
  #   convert_to_string_or_symbol(":example") # => :example
  #   convert_to_string_or_symbol("example")  # => "example"
  sig { params(string: String).returns(T.any(String, Symbol)) }
  def self.convert_to_string_or_symbol(string)
    return string.delete_prefix(":").to_sym if string.start_with?(":")

    string
  end

  sig { params(obj: T.untyped).returns(T.untyped) }
  def self.deep_stringify_symbols(obj)
    case obj
    when String
      # Escape leading : or \ to avoid confusion with stringified symbols
      # ":foo" -> "\:foo"
      # "\foo" -> "\\foo"
      if obj.start_with?(":", "\\")
        "\\#{obj}"
      else
        obj
      end
    when Symbol
      ":#{obj}"
    when Hash
      obj.to_h { |k, v| [deep_stringify_symbols(k), deep_stringify_symbols(v)] }
    when Array
      obj.map { |v| deep_stringify_symbols(v) }
    else
      obj
    end
  end

  sig { params(obj: T.untyped).returns(T.untyped) }
  def self.deep_unstringify_symbols(obj)
    case obj
    when String
      if obj.start_with?("\\")
        obj[1..]
      elsif obj.start_with?(":")
        obj.delete_prefix(":").to_sym
      else
        obj
      end
    when Hash
      obj.to_h { |k, v| [deep_unstringify_symbols(k), deep_unstringify_symbols(v)] }
    when Array
      obj.map { |v| deep_unstringify_symbols(v) }
    else
      obj
    end
  end

  sig {
    type_parameters(:U)
      .params(obj: T.all(T.type_parameter(:U), Object), compact_zero: T::Boolean, compact_false: T::Boolean)
      .returns(T.nilable(T.type_parameter(:U)))
  }
  def self.deep_compact_blank(obj, compact_zero: true, compact_false: true)
    obj = case obj
    when Hash
      obj.transform_values { |v| deep_compact_blank(v, compact_zero:, compact_false:) }
         .compact
    when Array
      obj.each_with_object([]) do |v, compacted|
        value = deep_compact_blank(v, compact_zero:, compact_false:)
        compacted << value unless value.nil?
      end
    else
      obj
    end

    return if (compact_false || obj != false) &&
              (obj.blank? || (compact_zero && obj.is_a?(Numeric) && obj.zero?))

    obj
  end
end
