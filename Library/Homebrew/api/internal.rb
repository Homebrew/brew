# typed: strict
# frozen_string_literal: true

require "cacheable"
require "api"
require "api/cask_struct"
require "api/formula_struct"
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

      # Data from one platform's packages file, held either as a byte-offset
      # index or, once fully parsed, as `formula_hashes` and `cask_hashes`.
      class PackagesCache < T::Struct
        prop :packages_index, T.nilable(Homebrew::API::PackagesIndex)
        prop :formula_hashes, T.nilable(T::Hash[String, T::Hash[String, T.untyped]])
        prop :cask_hashes, T.nilable(T::Hash[String, T::Hash[String, T.untyped]])
        prop :top_level_values, T::Hash[String, T.anything], default: {}
        prop :formula_structs, T::Hash[String, Homebrew::API::FormulaStruct], default: {}
        prop :cask_structs, T::Hash[String, Homebrew::API::CaskStruct], default: {}
      end

      Cache = type_template { { fixed: T::Hash[Utils::Bottles::Tag, PackagesCache] } }

      private_class_method :cache

      sig { returns(PackagesCache) }
      private_class_method def self.packages_cache
        cache[effective_tag] ||= PackagesCache.new
      end

      sig { void }
      def self.clear_cache
        super
        @effective_tags = nil
      end

      sig { params(json_contents: T::Hash[String, T.untyped]).void }
      private_class_method def self.cache_parsed_packages!(json_contents)
        packages_cache.packages_index = nil
        packages_cache.formula_hashes = json_contents["formulae"]
        packages_cache.cask_hashes = json_contents["casks"]
        packages_cache.top_level_values = %w[
          formula_aliases formula_renames cask_renames formula_tap_git_head cask_tap_git_head
          formula_tap_migrations cask_tap_migrations
        ].to_h { |key| [key, json_contents[key]] }
      end

      # Replaces a cached index with fully parsed payload data, for callers
      # that need every entry or when index validation fails.
      sig { void }
      private_class_method def self.materialize_packages_index!
        index = packages_cache.packages_index
        return if index.nil?

        packages_cache.packages_index = nil

        parsed = JSON.parse(index.payload, freeze: true)
        return unless parsed.is_a?(Hash)

        cache_parsed_packages!(parsed)
        Homebrew::API::PackagesIndex.write!(cached_packages_json_file_path, payload: index.payload, parsed:,
                                            source_stat: index.source_stat)
      end

      sig { returns(T::Boolean) }
      private_class_method def self.data_loaded?
        !packages_cache.formula_hashes.nil? || !packages_cache.packages_index.nil?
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
        top_level_values = packages_cache.top_level_values
        return top_level_values[key] if top_level_values.key?(key)

        top_level_values[key] = packages_cache.packages_index&.top_level_value(key)
      rescue Homebrew::API::PackagesIndex::Invalid
        materialize_packages_index!
        packages_cache.top_level_values[key]
      end
    end
  end
end

require "extend/os/api/internal"
