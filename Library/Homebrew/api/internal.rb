# typed: strict
# frozen_string_literal: true

require "cacheable"
require "api"
require "api/packages_index"
require "api/internal/casks"
require "api/internal/download"
require "api/internal/formulae"

module Homebrew
  module API
    # Helper functions for using the JSON internal API.
    module Internal
      extend T::Generic
      extend Cacheable

      Cache = type_template { { fixed: T::Hash[String, T.untyped] } }

      sig { returns(Cache) }
      private_class_method def self.cache
        (@caches ||= T.let({}, T.nilable(T::Hash[Utils::Bottles::Tag, Cache])))[effective_tag] ||= {}
      end

      sig { void }
      def self.clear_cache
        @caches&.clear
        @effective_tags = nil
      end

      sig { params(json_contents: T::Hash[String, T.untyped]).void }
      private_class_method def self.cache_parsed_packages!(json_contents)
        cache.delete("packages_index")
        cache["formula_aliases"] = json_contents["formula_aliases"]
        cache["formula_renames"] = json_contents["formula_renames"]
        cache["cask_renames"] = json_contents["cask_renames"]
        cache["formula_tap_git_head"] = json_contents["formula_tap_git_head"]
        cache["cask_tap_git_head"] = json_contents["cask_tap_git_head"]
        cache["formula_tap_migrations"] = json_contents["formula_tap_migrations"]
        cache["cask_tap_migrations"] = json_contents["cask_tap_migrations"]
        cache["formula_hashes"] = json_contents["formulae"]
        cache["cask_hashes"] = json_contents["casks"]
      end

      # Replaces a cached index with fully parsed payload data, for callers
      # that need every entry or when index validation fails.
      sig { void }
      private_class_method def self.materialize_packages_index!
        index = cache.delete("packages_index")
        return unless index.is_a?(Homebrew::API::PackagesIndex)

        parsed = JSON.parse(index.payload, freeze: true)
        return unless parsed.is_a?(Hash)

        cache_parsed_packages!(parsed)
        Homebrew::API::PackagesIndex.write!(cached_packages_json_file_path, payload: index.payload, parsed:,
                                            source_stat: index.source_stat)
      end

      sig { returns(T::Boolean) }
      private_class_method def self.data_loaded?
        cache.key?("formula_hashes") || cache.key?("packages_index")
      end

      sig { void }
      private_class_method def self.ensure_formula_data!
        return if data_loaded?

        updated = download_and_cache_data!
        write_formula_names_and_aliases(regenerate: updated)
      end

      sig { void }
      private_class_method def self.ensure_cask_data!
        return if data_loaded?

        updated = download_and_cache_data!
        write_cask_names(regenerate: updated)
      end

      sig { params(key: String).returns(T.untyped) }
      private_class_method def self.packages_value(key)
        return cache[key] if cache.key?(key)

        cache[key] = cache["packages_index"].top_level_value(key)
      rescue Homebrew::API::PackagesIndex::Invalid
        materialize_packages_index!
        cache[key]
      end
    end
  end
end

require "extend/os/api/internal"
