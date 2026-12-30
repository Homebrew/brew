# typed: strict
# frozen_string_literal: true

# Only excuse type failures caused by test doubles. Matching Sorbet's error
# text can hide unrelated errors in collections, especially when truncated.
module SorbetDoubles
  # Runtime checks here could re-enter the error handler for a double that stubs is_a?.
  T::Sig::WithoutRuntime.sig { params(type: T::Types::Base, value: Object).returns(T::Boolean) }
  def self.valid?(type, value)
    return true if type.valid?(value)

    if type.is_a?(T::Types::Union)
      return type.types.any? { |member| valid?(member, value) }
    end

    # A double can stub is_a?, so match its actual class.
    case value
    when RSpec::Mocks::TestDouble
      # RSpec does not expose the verifying double's target publicly.
      reference = value.instance_variable_get(:@doubled_module) # rubocop:disable Homebrew/NoInstanceVariableAccessInTests
      target = reference&.target
      return true if target.nil?

      case value
      when RSpec::Mocks::InstanceVerifyingDouble
        return type.is_a?(T::Types::Simple) && target.ancestors.include?(type.raw_type)
      else
        return type.valid?(target)
      end
    end

    valid_collection?(type, value)
  end

  T::Sig::WithoutRuntime.sig { params(type: T::Types::Base, value: Object).returns(T::Boolean) }
  private_class_method def self.valid_collection?(type, value)
    case type
    when T::Types::FixedArray
      value.is_a?(Array) && value.size == type.types.size &&
        type.types.each_with_index.all? { |member, i| valid?(member, value[i]) }
    when T::Types::FixedHash
      value.is_a?(Hash) && (value.keys - type.types.keys).empty? &&
        type.types.all? { |key, member| valid?(member, value[key]) }
    when T::Types::TypedHash
      value.is_a?(Hash) && value.all? { |k, v| valid?(type.keys, k) && valid?(type.values, v) }
    when T::Types::TypedArray
      value.is_a?(Array) && value.all? { |item| valid?(type.type, item) }
    else
      false
    end
  end
end

T::Configuration.inline_type_error_handler = lambda do |error, opts|
  type = opts[:type]
  raise error unless type
  raise error unless SorbetDoubles.valid?(T::Utils.coerce(type), opts.fetch(:value))
end

T::Configuration.call_validation_error_handler = lambda do |_signature, opts|
  type = T::Utils.coerce(opts.fetch(:type))
  raise TypeError, opts.fetch(:pretty_message) unless SorbetDoubles.valid?(type, opts.fetch(:value))
end
