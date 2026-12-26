# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    class CaskStruct
      sig { params(languages: T::Array[String]).returns(CaskStruct) }
      def localise(languages)
        variation = language_variation(languages)
        return self if variation.nil?

        overrides = T.cast(variation[:overrides], T.nilable(T::Hash[String, T.anything]))
        return self if overrides.blank?

        serialised_overrides = T.cast(::Utils.deep_stringify_symbols(overrides), T::Hash[String, T.untyped])
        self.class.deserialize(serialize.merge(serialised_overrides))
      end

      sig { params(languages: T::Array[String]).returns(T.nilable(String)) }
      def language(languages)
        variation = language_variation(languages)
        T.cast(variation&.[](:value), T.nilable(String))
      end

      private

      sig { params(languages: T::Array[String]).returns(T.nilable(LanguageVariation)) }
      def language_variation(languages)
        locale_groups = language_variations.map do |variation|
          T.cast(variation[:languages], T::Array[String])
        end
        languages.each do |language|
          locale = Locale.parse(language)
          group = T.cast(locale.detect(locale_groups), T.nilable(T::Array[String]))
          if group
            return language_variations.find do |variation|
              T.cast(variation[:languages], T::Array[String]) == group
            end
          end
        rescue Locale::ParserError
          next
        end

        language_variations.find do |variation|
          T.cast(variation[:default], T.nilable(T::Boolean)) == true
        end
      end

      sig {
        type_parameters(:U)
          .params(
            value:  T.type_parameter(:U),
            appdir: String,
          )
          .returns(T.type_parameter(:U))
      }
      def deep_remove_placeholders(value, appdir)
        value = case value
        when Hash
          value.transform_values do |v|
            deep_remove_placeholders(v, appdir)
          end
        when Array
          value.map do |v|
            deep_remove_placeholders(v, appdir)
          end
        when String
          value.gsub(HOMEBREW_HOME_PLACEHOLDER, Dir.home)
               .gsub(HOMEBREW_PREFIX_PLACEHOLDER, HOMEBREW_PREFIX.to_s)
               .gsub(HOMEBREW_CELLAR_PLACEHOLDER, HOMEBREW_CELLAR.to_s)
               .gsub(HOMEBREW_CASK_APPDIR_PLACEHOLDER, appdir)
        else
          value
        end

        T.cast(value, T.type_parameter(:U))
      end
    end
  end
end
