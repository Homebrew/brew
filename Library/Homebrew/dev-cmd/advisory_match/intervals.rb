# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        # Only complete introduced/fixed pairs can be automatically narrowed.
        # Other event types and range metadata remain protected for review.
        sig {
          params(existing: T::Hash[String, T.untyped])
            .returns(T.nilable(T::Array[Homebrew::Vulns::Match::Interval]))
        }
        def terminal_intervals(existing)
          ranges = existing.dig("affected", 0, "ranges")
          return if !ranges.is_a?(Array) || ranges.empty?

          intervals_for_ranges(ranges)
        end

        sig { params(ranges: T.untyped).returns(T::Array[T.untyped]) }
        def homebrew_ranges(ranges)
          Array(ranges).select do |range|
            range.is_a?(Hash) && range["type"] == "ECOSYSTEM"
          end
        end

        private

        sig { params(ranges: T::Array[Object]).returns(T.nilable(T::Array[Homebrew::Vulns::Match::Interval])) }
        def intervals_for_ranges(ranges)
          intervals = T.let([], T::Array[Homebrew::Vulns::Match::Interval])
          ranges.each do |range|
            return nil if !range.is_a?(Hash) || range["type"] != "ECOSYSTEM"
            return nil if (range.keys - %w[type events]).any?

            events = range["events"]
            return nil if !events.is_a?(Array) || events.empty? || events.length.odd?

            previous_fixed = T.let(nil, T.nilable(String))
            events.each_slice(2) do |introduced, fixed|
              first = event_version(introduced, "introduced")
              last = event_version(fixed, "fixed")
              return nil if !first || !last

              interval = Homebrew::Vulns::Match::Interval.new(introduced: first, fixed: last)
              return nil unless interval.valid?
              return nil if previous_fixed && PkgVersion.parse(first) < PkgVersion.parse(previous_fixed)

              intervals << interval
              previous_fixed = last
            end
          end
          Homebrew::Vulns::Match::Interval.union(intervals)
        end

        sig { params(event: Object, key: String).returns(T.nilable(String)) }
        def event_version(event, key)
          return if !event.is_a?(Hash) || event.keys != [key]

          value = event[key]
          value if value.is_a?(String)
        end

        sig {
          params(existing: T::Hash[String, T.anything], candidate: T::Hash[Symbol, T.anything], revalidated: T::Boolean)
            .returns(T::Boolean)
        }
        def compatible_ranges?(existing, candidate, revalidated:)
          existing_basis = range_basis(existing)
          candidate_basis = range_basis(candidate)
          return true if existing_basis == candidate_basis

          ranges = JSON.parse(JSON.generate(candidate)).dig("affected", 0, "ranges")
          existing_ranges = case (affected = existing["affected"])
          when Array
            affected.dig(0, "ranges")
          end
          no_reviewed_ranges = Array(existing_ranges).none? do |range|
            Homebrew::Vulns::OsvExport.ranges_open?([range]) ||
              Homebrew::Vulns::OsvExport.ranges_terminal?([range])
          end
          compatible = ranges == existing_ranges || (@close_open_ranges && no_reviewed_ranges)
          return true if compatible && (revalidated || Homebrew::Vulns::OsvExport.ranges_open?(ranges))

          fields = (existing_basis.keys | candidate_basis.keys).reject do |key|
            existing_basis[key] == candidate_basis[key]
          end
          Utils::Output.onoe "#{candidate[:id]}: reviewed range basis changed (#{fields.join(", ")}); " \
                             "leaving it unchanged.\n" \
                             "Run advisory-match for this formula with --json and history enabled,\n" \
                             "then review and update its ranges and provenance together."
          @basis_changed += 1
          Homebrew.failed = true
          false
        end
      end
    end
  end
end
