# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(content: String).returns(String) }
      def expand_template_tokens(content)
        content.gsub(/\{\{([A-Za-z_][\w.]*)\}\}/) do |match|
          token = match.delete_prefix("{{").delete_suffix("}}")
          value = case token
          when "HOMEBREW_BREW_FILE" then HOMEBREW_BREW_FILE
          when "HOMEBREW_CELLAR" then HOMEBREW_CELLAR
          when "HOMEBREW_PREFIX" then HOMEBREW_PREFIX
          when "formula_name" then context_value(:name)&.to_s
          when "name" then context_name
          when "arch" then context_arch
          when "token" then context_value(:token)&.to_s
          when "user" then ENV.fetch("USER")
          when "version" then context_version
          when "version.major" then context_version_major
          when "version.major_minor" then context_version_major_minor
          else
            root_path(token, nil) if CONTENT_PATH_TOKENS.include?(token)
          end
          value.nil? ? match : value.to_s
        end
      end

      sig { returns(T.nilable(String)) }
      def context_name
        value = context_value(:name) || context_value(:token)
        value&.to_s
      end

      sig { returns(T.nilable(String)) }
      def context_arch
        # Casks without a matching `arch` stanza value expand to an empty
        # string, matching the deprecated `postflight` block.
        return unless @context.respond_to?(:arch)

        context_value(:arch).to_s
      end

      sig { returns(T.nilable(String)) }
      def context_version
        context_value(:version)&.to_s
      end

      sig { returns(T.nilable(String)) }
      def context_version_major
        context_version_value = context_version
        return if context_version_value.blank?

        Version.new(context_version_value).major&.to_s
      end

      sig { returns(T.nilable(String)) }
      def context_version_major_minor
        context_version_value = context_version
        return if context_version_value.blank?

        Version.new(context_version_value).major_minor.to_s
      end

      sig { params(spec: PathSpec).returns(Pathname) }
      def resolve_path(spec)
        path = Pathname(expand_template_tokens(spec.fetch("path")))
        base = spec["base"]

        return path.expand_path if base.blank? || base == "absolute"
        return path if base == "relative"

        root_path(base, spec["formula"])/path
      end
    end
  end
end
