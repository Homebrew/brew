# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Internal
      sig { params(name: String).returns(Homebrew::API::FormulaStruct) }
      def self.formula_struct(name)
        return cache["formula_structs"][name] if cache.key?("formula_structs") && cache["formula_structs"].key?(name)

        hash = formula_hash(name)
        raise "No formula found for #{name}" unless hash

        struct = Homebrew::API::FormulaStruct.deserialize(hash, bottle_tag: effective_tag)

        cache["formula_structs"] ||= {}
        cache["formula_structs"][name] = struct

        struct
      end

      sig { params(regenerate: T::Boolean).void }
      def self.write_formula_names_and_aliases(regenerate: false)
        download_and_cache_data! unless data_loaded?

        Homebrew::API.write_names_file!("formula", regenerate:) { formula_names }
        # Renames resolve like aliases in lightweight formula lookups.
        Homebrew::API.write_aliases_file!("formula", regenerate:) { formula_aliases.merge(formula_renames) }
        Homebrew::API.write_executables_file!(regenerate:, source: cached_packages_json_file_path) { formula_hashes }
      end

      # Whether internal packages API data is already loaded, as full hashes
      # or a byte-offset index, so callers can use it opportunistically
      # without triggering a download and full JSON parse.
      sig { returns(T::Boolean) }
      def self.formula_hashes_cached?
        data_loaded?
      end

      sig { returns(T::Hash[String, T::Hash[String, T.untyped]]) }
      def self.formula_hashes
        ensure_formula_data!
        materialize_packages_index! unless cache.key?("formula_hashes")

        cache["formula_hashes"]
      end

      sig { params(name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def self.formula_hash(name)
        ensure_formula_data!
        return cache["formula_hashes"][name] if cache.key?("formula_hashes")

        begin
          cache["packages_index"].formula_hash(name)
        rescue Homebrew::API::PackagesIndex::Invalid
          materialize_packages_index!
          cache["formula_hashes"][name]
        end
      end

      sig { returns(T::Array[String]) }
      def self.formula_names
        ensure_formula_data!
        return cache["formula_hashes"].keys if cache.key?("formula_hashes")

        cache["packages_index"].formula_names
      end

      sig { params(name: String).returns(T::Boolean) }
      def self.formula_name?(name)
        ensure_formula_data!
        return cache["formula_hashes"].key?(name) if cache.key?("formula_hashes")

        cache["packages_index"].formula_name?(name)
      end

      sig { returns(T::Hash[String, String]) }
      def self.formula_aliases
        ensure_formula_data!
        packages_value("formula_aliases")
      end

      sig { returns(T::Hash[String, String]) }
      def self.formula_renames
        ensure_formula_data!
        packages_value("formula_renames")
      end

      sig { returns(T::Hash[String, String]) }
      def self.formula_tap_migrations
        ensure_formula_data!
        packages_value("formula_tap_migrations")
      end

      sig { returns(String) }
      def self.formula_tap_git_head
        ensure_formula_data!
        packages_value("formula_tap_git_head")
      end

      # Names of formulae whose API data includes any of `texts`, or `nil` when
      # the data isn't held as an index of the signed payload.
      sig { params(texts: T::Array[String]).returns(T.nilable(T::Array[String])) }
      def self.formula_names_including(texts)
        ensure_formula_data!
        cache["packages_index"]&.names_including("formulae", texts)
      end
    end
  end
end
