# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    sig { params(path: Pathname).returns(T.nilable(Tap)) }
    def self.tap_from_source_download(path)
      path = path.expand_path
      source_relative_path = path.relative_path_from(Homebrew::API::HOMEBREW_CACHE_API_SOURCE)
      return if source_relative_path.to_s.start_with?("../")

      org, repo = source_relative_path.each_filename.first(2)
      return if org.blank? || repo.blank?

      Tap.fetch(org, repo)
    end

    sig { returns(T::Array[String]) }
    def self.formula_names
      Homebrew::API::Internal.formula_names
    end

    sig { params(name: String).returns(T::Boolean) }
    def self.formula_name?(name)
      Homebrew::API::Internal.formula_name?(name)
    end

    sig { returns(T::Hash[String, String]) }
    def self.formula_aliases
      Homebrew::API::Internal.formula_aliases
    end

    sig { returns(T::Hash[String, String]) }
    def self.formula_renames
      Homebrew::API::Internal.formula_renames
    end

    sig { returns(T::Hash[String, String]) }
    def self.formula_tap_migrations
      Homebrew::API::Internal.formula_tap_migrations
    end

    sig { returns(T::Array[String]) }
    def self.cask_tokens
      Homebrew::API::Internal.cask_names
    end

    sig { params(token: String).returns(T::Boolean) }
    def self.cask_token?(token)
      Homebrew::API::Internal.cask_name?(token)
    end

    sig { returns(T::Hash[String, String]) }
    def self.cask_renames
      Homebrew::API::Internal.cask_renames
    end

    sig { returns(T::Hash[String, String]) }
    def self.cask_tap_migrations
      Homebrew::API::Internal.cask_tap_migrations
    end

    sig { returns(Pathname) }
    def self.cached_cask_json_file_path
      Homebrew::API::Internal.cached_packages_json_file_path
    end
  end
end
