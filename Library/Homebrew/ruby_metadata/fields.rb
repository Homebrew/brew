# typed: strict
# frozen_string_literal: true

module Homebrew
  module RubyMetadata
    # Preserve the distinction between an absent declaration and one Prism did not read.
    module Fields
      sig { params(names: String).void }
      def mark_unavailable(*names)
        @unavailable_fields ||= T.let([], T.nilable(T::Array[String]))
        @unavailable_fields |= names
      end

      sig { returns(T::Hash[String, T.nilable(T::Array[String])]) }
      def unavailable_metadata
        fields = @unavailable_fields
        return {} unless fields

        { "unavailable_fields" => fields, **fields.to_h { |name| [name, nil] } }
      end
    end
  end
end
