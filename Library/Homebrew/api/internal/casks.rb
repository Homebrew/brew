# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Internal
      sig { params(name: String).returns(Homebrew::API::CaskStruct) }
      def self.cask_struct(name)
        struct = packages_cache.cask_structs[name]
        return struct if struct

        hash = cask_hash(name)
        raise "No cask found for #{name}" unless hash

        struct = Homebrew::API::CaskStruct.deserialize(hash)

        packages_cache.cask_structs[name] = struct
      end

      sig { params(regenerate: T::Boolean).void }
      def self.write_cask_names(regenerate: false)
        download_and_cache_data! unless data_loaded?

        Homebrew::API.write_names_file!("cask", regenerate:) { cask_names }
      end

      sig { returns(T::Hash[String, T::Hash[String, T.untyped]]) }
      def self.cask_hashes
        ensure_cask_data!
        materialize_packages_index! if packages_cache.cask_hashes.nil?

        packages_cache.cask_hashes || raise("No cask data found in #{cached_packages_json_file_path}")
      end

      sig { params(name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def self.cask_hash(name)
        ensure_cask_data!
        index = packages_cache.packages_index
        index ? index.cask_hash(name) : cask_hashes[name]
      rescue Homebrew::API::PackagesIndex::Invalid
        cask_hashes[name]
      end

      # Tokens of casks whose API data includes any of `texts`, or `nil` when
      # the data isn't held as an index of the signed payload.
      sig { params(texts: T::Array[String]).returns(T.nilable(T::Array[String])) }
      def self.cask_tokens_including(texts)
        ensure_cask_data!
        packages_cache.packages_index&.names_including("casks", texts)
      end

      sig { returns(T::Array[String]) }
      def self.cask_names
        ensure_cask_data!
        packages_cache.packages_index&.cask_names || cask_hashes.keys
      end

      sig { params(name: String).returns(T::Boolean) }
      def self.cask_name?(name)
        ensure_cask_data!
        index = packages_cache.packages_index
        index ? index.cask_name?(name) : cask_hashes.key?(name)
      end

      sig { returns(T::Hash[String, String]) }
      def self.cask_renames
        ensure_cask_data!
        packages_value("cask_renames")
      end

      sig { returns(T::Hash[String, String]) }
      def self.cask_tap_migrations
        ensure_cask_data!
        packages_value("cask_tap_migrations")
      end

      sig { returns(String) }
      def self.cask_tap_git_head
        ensure_cask_data!
        packages_value("cask_tap_git_head")
      end
    end
  end
end
