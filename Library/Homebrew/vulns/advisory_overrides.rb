# typed: strict
# frozen_string_literal: true

require "vulns/identify"
require "yaml"

module Homebrew
  module Vulns
    # Reviewed formula identity and candidate-specific corrections for advisory
    # matching. These are intentionally keyed by formula, and range corrections
    # are further keyed by upstream advisory identifier, so a bad upstream range
    # cannot silently change unrelated matches.
    class AdvisoryOverrides
      class Error < RuntimeError; end

      class RegistryPackageOverride < T::Struct
        const :ecosystem, String
        const :name, String
      end

      class Entry < T::Struct
        const :state, T.nilable(Symbol)
        const :fixed_in, T.nilable(String)
        const :fixed_in_overridden, T::Boolean
      end

      VALID_STATES = [:affected, :fixed, :not_applicable].freeze
      private_constant :VALID_STATES

      REGISTRY_PACKAGE_KEYS = %w[ecosystem name].freeze
      private_constant :REGISTRY_PACKAGE_KEYS

      sig { params(path: Pathname).returns(AdvisoryOverrides) }
      def self.from_file(path)
        new(YAML.safe_load(path.read, permitted_classes: [], permitted_symbols: [], aliases: false))
      rescue Psych::Exception => e
        raise Error, "Failed to parse advisory overrides at #{path}: #{e.message}"
      end

      # Keep formula and advisory entry validation, including the effective
      # override requirement, in sync with advisory-database spec/overrides_spec.rb.
      sig { params(data: T.untyped).void }
      def initialize(data)
        @skipped_formulae = T.let({}, T::Hash[String, T::Boolean])
        @registry_packages = T.let({}, T::Hash[String, RegistryPackageOverride])
        @advisories = T.let({}, T::Hash[String, T::Hash[String, Entry]])
        @preserved_homebrew_ranges = T.let({}, T::Hash[String, T::Array[String]])
        @excluded_aliases = T.let({}, T::Hash[String, T::Hash[String, T::Array[String]]])

        hash(data, "top level").each do |formula_name, raw_formula|
          raise Error, "Formula names must be strings" unless formula_name.is_a?(String)

          formula = hash(raw_formula, formula_name)
          reject_unknown_keys(formula, %w[skip advisories registry_package], formula_name)

          @skipped_formulae[formula_name] = true if boolean(formula, "skip", formula_name)

          if formula.key?("registry_package")
            location = "#{formula_name}.registry_package"
            package = hash(formula.fetch("registry_package"), location)
            reject_unknown_keys(package, REGISTRY_PACKAGE_KEYS, location)
            missing = REGISTRY_PACKAGE_KEYS - package.keys
            raise Error, "#{location} is missing key(s): #{missing.join(", ")}" if missing.any?

            ecosystem = nonblank_string(package.fetch("ecosystem"), "#{location}.ecosystem")
            name = nonblank_string(package.fetch("name"), "#{location}.name")
            unless Identify.registry_package_for(ecosystem:, name:)
              raise Error, "#{location} must identify a supported registry package with a canonical OSV name"
            end

            @registry_packages[formula_name] = RegistryPackageOverride.new(ecosystem:, name:)
          end
          next unless formula.key?("advisories")

          raw_advisories = hash(formula.fetch("advisories"), "#{formula_name}.advisories")
          parsed = T.let({}, T::Hash[String, Entry])
          raw_advisories.each do |identifier, raw_entry|
            raise Error, "#{formula_name} advisory identifiers must be strings" unless identifier.is_a?(String)

            parse_advisory(formula_name, identifier, raw_entry, parsed)
          end
          @advisories[formula_name] = parsed.freeze
        end
        @skipped_formulae.freeze
        @registry_packages.freeze
        @advisories.freeze
        @preserved_homebrew_ranges.each_value(&:freeze)
        @preserved_homebrew_ranges.freeze
        @excluded_aliases.each_value(&:freeze)
        @excluded_aliases.freeze
      end

      sig { params(formula_name: String).returns(T::Boolean) }
      def skip_formula?(formula_name)
        @skipped_formulae.key?(formula_name)
      end

      sig { params(formula_name: String).returns(T.nilable(RegistryPackageOverride)) }
      def registry_package_override(formula_name)
        @registry_packages[formula_name]
      end

      # Key by the actual source record, before alias resolution or grouping.
      sig { params(formula_name: String, identifier: String).returns(T::Array[String]) }
      def excluded_aliases(formula_name, identifier)
        @excluded_aliases.fetch(formula_name, {}).fetch(identifier, [])
      end

      sig { params(formula_name: String, identifiers: T::Array[String]).returns(T.nilable(Entry)) }
      def advisory_override(formula_name, identifiers)
        formula = @advisories[formula_name]
        return unless formula

        identifiers.each do |identifier|
          override = formula[identifier]
          return override if override
        end
        nil
      end

      # A protection under any alias applies to the whole family, independently
      # of whichever alias supplies the upstream state or version override.
      sig { params(formula_name: String, identifiers: T::Array[String]).returns(T::Boolean) }
      def preserve_homebrew_ranges?(formula_name, identifiers)
        @preserved_homebrew_ranges.fetch(formula_name, []).intersect?(identifiers)
      end
    end

    require_relative "advisory_overrides/validation"
  end
end
