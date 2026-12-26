# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    # Class corresponding to the `version` stanza.
    class Version < ::String
      DIVIDERS = T.let({
        "." => :dots,
        "-" => :hyphens,
        "_" => :underscores,
      }.freeze, T::Hash[String, Symbol])

      divider_pattern = DIVIDERS.keys.map { |v| Regexp.quote(v) }.join("|")
      DIVIDER_REGEX = /(?:#{divider_pattern})/

      MAJOR_MINOR_PATCH_REGEX = /^([^.,:]+)(?:.([^.,:]+)(?:.([^.,:]+))?)?/

      INVALID_CHARACTERS = /[^0-9a-zA-Z.,:\-_+ ]/

      class << self
        private

        sig { params(divider: String).void }
        def define_divider_methods(divider)
          define_divider_deletion_method(divider)
          define_divider_conversion_methods(divider)
        end

        sig { params(divider: String).void }
        def define_divider_deletion_method(divider)
          method_name = deletion_method_name(divider)
          define_method(method_name) do
            T.bind(self, Version)
            version { delete(divider) }
          end
        end

        sig { params(divider: String).returns(String) }
        def deletion_method_name(divider)
          "no_#{DIVIDERS[divider]}"
        end

        sig { params(left_divider: String).void }
        def define_divider_conversion_methods(left_divider)
          (DIVIDERS.keys - [left_divider]).each do |right_divider|
            define_divider_conversion_method(left_divider, right_divider)
          end
        end

        sig { params(left_divider: String, right_divider: String).void }
        def define_divider_conversion_method(left_divider, right_divider)
          method_name = conversion_method_name(left_divider, right_divider)
          define_method(method_name) do
            T.bind(self, Version)
            version { gsub(left_divider, right_divider) }
          end
        end

        sig { params(left_divider: String, right_divider: String).returns(String) }
        def conversion_method_name(left_divider, right_divider)
          "#{DIVIDERS[left_divider]}_to_#{DIVIDERS[right_divider]}"
        end
      end

      DIVIDERS.each_key do |divider|
        define_divider_methods(divider)
      end

      sig { returns(T.nilable(T.any(String, Symbol))) }
      attr_reader :raw_version

      sig { params(raw_version: T.nilable(T.any(String, Symbol))).void }
      def initialize(raw_version)
        @raw_version = raw_version
        super(raw_version.to_s)

        invalid = invalid_characters
        raise TypeError, "#{raw_version} contains invalid characters: #{invalid.uniq.join}!" if invalid.present?
      end

      sig { returns(T::Array[T.any(T::Array[String], String)]) }
      def invalid_characters
        return [] if raw_version.blank? || latest?

        raw_version.to_s.scan(INVALID_CHARACTERS)
      end

      sig { returns(T::Boolean) }
      def unstable?
        return false if latest?

        s = downcase.delete(".").gsub(/[^a-z\d]+/, "-")

        return true if s.match?(/(\d+|\b)(alpha|beta|preview|rc|dev|canary|snapshot)(\d+|\b)/i)
        return true if s.match?(/\A[a-z\d]+(-\d+)*-?(a|b|pre)(\d+|\b)/i)

        false
      end

      sig { returns(T::Boolean) }
      def latest?
        to_s == "latest"
      end

      private

      sig { params(_block: T.proc.returns(T.nilable(String))).returns(T.self_type) }
      def version(&_block)
        return self if empty? || latest?

        self.class.new(yield)
      end
    end

    require_relative "version/components"
  end
end
