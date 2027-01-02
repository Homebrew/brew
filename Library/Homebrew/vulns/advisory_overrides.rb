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

      private

      sig {
        params(formula_name: String, identifier: String, raw_entry: T.anything, parsed: T::Hash[String, Entry])
          .void
      }
      def parse_advisory(formula_name, identifier, raw_entry, parsed)
        location = "#{formula_name}.advisories.#{identifier}"
        entry = hash(raw_entry, location)
        reject_unknown_keys(entry, %w[range_state upstream_fixed_in preserve_homebrew_ranges excluded_aliases],
                            location)

        excluded = excluded_aliases_for(identifier, location, entry)
        if excluded.any?
          (@excluded_aliases[formula_name] ||= {})[identifier] = excluded.uniq.freeze
        end

        preserve_ranges = boolean(entry, "preserve_homebrew_ranges", location)
        (@preserved_homebrew_ranges[formula_name] ||= []) << identifier if preserve_ranges

        state = range_state(entry, location)

        fixed_in_overridden = entry.key?("upstream_fixed_in")
        fixed_in = entry["upstream_fixed_in"]
        if !fixed_in.nil? && !fixed_in.is_a?(String)
          raise Error, "#{location}.upstream_fixed_in must be a string or null"
        end

        if state.nil? && !fixed_in_overridden
          raise Error, "#{location} must override at least one field" if !preserve_ranges && excluded.empty?

          return
        end

        parsed[identifier] = Entry.new(state:, fixed_in:, fixed_in_overridden:)
      end

      sig { params(identifier: String, location: String, entry: T::Hash[String, Object]).returns(T::Array[String]) }
      def excluded_aliases_for(identifier, location, entry)
        excluded = entry.fetch("excluded_aliases", [])
        if !excluded.is_a?(Array) || excluded.any? { |id| !id.is_a?(String) || !id.match?(/\S/) } ||
           excluded.include?(identifier) || (entry.key?("excluded_aliases") && excluded.empty?)
          raise Error, "#{location}.excluded_aliases must be a non-empty " \
                       "array of other advisory identifiers"
        end

        excluded
      end

      sig { params(entry: T::Hash[String, Object], location: String).returns(T.nilable(Symbol)) }
      def range_state(entry, location)
        return unless entry.key?("range_state")

        raw_state = entry.fetch("range_state")
        state = raw_state.to_sym if raw_state.is_a?(String)
        if state.nil? || VALID_STATES.exclude?(state)
          raise Error, "#{location}.range_state must be " \
                       "affected, fixed, or not_applicable"
        end

        state
      end

      sig { params(mapping: T::Hash[String, T.anything], key: String, location: String).returns(T::Boolean) }
      def boolean(mapping, key, location)
        value = mapping.fetch(key, false)
        case value
        when TrueClass, FalseClass
          return value
        end

        raise Error, "#{location}.#{key} must be true or false"
      end

      sig { params(value: T.untyped, location: String).returns(T::Hash[T.untyped, T.untyped]) }
      def hash(value, location)
        return value if value.is_a?(Hash)

        raise Error, "#{location} must be a mapping"
      end

      sig { params(value: T.anything, location: String).returns(String) }
      def nonblank_string(value, location)
        case value
        when String
          return value if value.match?(/\S/)
        end

        raise Error, "#{location} must be a non-blank string"
      end

      sig {
        params(value: T::Hash[T.untyped, T.untyped], allowed: T::Array[String], location: String).void
      }
      def reject_unknown_keys(value, allowed, location)
        unknown = value.keys - allowed
        return if unknown.empty?

        raise Error, "#{location} has unknown key(s): #{unknown.join(", ")}"
      end
    end
  end
end
