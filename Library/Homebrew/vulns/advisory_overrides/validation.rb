# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class AdvisoryOverrides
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

        excluded = entry.fetch("excluded_aliases", [])
        if !excluded.is_a?(Array) || excluded.any? { |id| !id.is_a?(String) || !id.match?(/\S/) } ||
           excluded.include?(identifier) || (entry.key?("excluded_aliases") && excluded.empty?)
          raise Error, "#{location}.excluded_aliases must be a non-empty " \
                       "array of other advisory identifiers"
        end
        if excluded.any?
          (@excluded_aliases[formula_name] ||= {})[identifier] = excluded.uniq.freeze
        end

        preserve_ranges = boolean(entry, "preserve_homebrew_ranges", location)
        (@preserved_homebrew_ranges[formula_name] ||= []) << identifier if preserve_ranges

        state = T.let(nil, T.nilable(Symbol))
        if entry.key?("range_state")
          raw_state = entry.fetch("range_state")
          state = raw_state.to_sym if raw_state.is_a?(String)
          if state.nil? || VALID_STATES.exclude?(state)
            raise Error, "#{location}.range_state must be " \
                         "affected, fixed, or not_applicable"
          end
        end

        fixed_in_overridden = entry.key?("upstream_fixed_in")
        fixed_in = entry["upstream_fixed_in"]
        if !fixed_in.nil? && !fixed_in.is_a?(String)
          raise Error, "#{location}.upstream_fixed_in must be a string or null"
        end
        if state.nil? && !fixed_in_overridden && !preserve_ranges && excluded.empty?
          raise Error, "#{location} must override at least one field"
        end

        return if state.nil? && !fixed_in_overridden

        parsed[identifier] = Entry.new(state:, fixed_in:, fixed_in_overridden:)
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
