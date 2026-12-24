# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Dsl
      sig { params(value: Object, type: T.any(T.class_of(Hash), T.class_of(String)), description: String).void }
      def validate_type!(value, type, description)
        raise "#{description} must be a #{type}" unless value.is_a?(type)
      end
      private :validate_type!

      sig { params(name: String).returns(String) }
      def self.sanitize_brew_name(name)
        name = name.downcase
        return name unless name.match?(HOMEBREW_PACKAGE_REFERENCE_REGEX)

        tap, _, formula = name.rpartition("/")
        return name if tap.empty?
        return formula if tap == "homebrew/homebrew"

        "#{sanitize_tap_name(tap)}/#{formula}"
      end

      sig { params(name: String).returns(String) }
      def self.sanitize_tap_name(name)
        name = name.downcase
        return name unless name.match?(/\A#{HOMEBREW_TAP_NAME_REGEX.source}\z/o)

        name.sub("/homebrew-", "/")
      end

      sig { params(name: String).returns(String) }
      def self.sanitize_cask_name(name)
        require "utils"
        Utils.name_from_full_name(name).downcase
      end
    end
  end
end
