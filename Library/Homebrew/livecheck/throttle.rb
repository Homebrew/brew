# typed: strict
# frozen_string_literal: true

require "livecheck/throttle/history"

module Homebrew
  module Livecheck
    # Release selection and version-update history for throttling.
    module Throttle
      extend T::Helpers

      requires_ancestor { T.class_of(Livecheck) }

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), match_version_map: T::Hash[String, Version],
               latest: Version, throttle_rate: T.nilable(Integer), throttle_days: T.nilable(Integer), debug: T::Boolean,
               verbose: T::Boolean).returns(T.nilable(Version))
      }
      def throttled_version(formula_or_cask, match_version_map, latest, throttle_rate: nil, throttle_days: nil,
                            debug: false, verbose: false)
        throttled_match_version_map = if throttle_rate
          match_version_map.select do |_match, version|
            throttle_allows_bump?(formula_or_cask, version, throttle_rate:)
          end
        else
          {}
        end

        latest_throttled = if throttle_days &&
                              throttle_allows_bump?(formula_or_cask, latest, throttle_days:)
          latest
        elsif (version = throttled_match_version_map.values.max_by do |v|
          LivecheckVersion.create(formula_or_cask, v)
        end)
          Version.new(version)
        end

        if debug
          print_matches(throttled_match_version_map, heading: "Matched Throttled Versions", verbose:)

          if latest_throttled == latest && throttled_match_version_map.blank?
            puts Tty.strip_ansi("#{latest_throttled} (throttle interval elapsed)")
          end
        end
        latest_throttled
      end

      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          version:         T.any(String, Version),
          throttle_rate:   T.nilable(Integer),
          throttle_days:   T.nilable(Integer),
        ).returns(T::Boolean)
      }
      def throttle_allows_bump?(formula_or_cask, version, throttle_rate: nil, throttle_days: nil)
        return true if throttle_rate.nil? && throttle_days.nil?

        unless throttle_rate.nil?
          version = Version.new(version) unless version.is_a?(Version)
          return true if version.patch.to_i.modulo(throttle_rate).zero?
        end

        !throttle_days.nil? && throttle_interval_elapsed?(formula_or_cask, throttle_days)
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(Integer)) }
      def formula_or_cask_last_updated_timestamp(formula_or_cask)
        tap = formula_or_cask.tap
        return if tap.nil?
        return unless tap.git?
        return unless Utils::Git.available?

        if formula_or_cask.is_a?(Formula)
          timestamp = formula_last_version_update_timestamp(formula_or_cask, tap:)
          return timestamp if timestamp.present?
        end

        formula_or_cask_last_commit_timestamp(formula_or_cask, tap)
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), days: Integer).returns(T::Boolean) }
      def throttle_interval_elapsed?(formula_or_cask, days)
        return false if days <= 0

        last_updated_timestamp = formula_or_cask_last_updated_timestamp(formula_or_cask)
        return false if last_updated_timestamp.nil?

        elapsed_seconds = Time.now.to_i - last_updated_timestamp
        elapsed_seconds >= (days * 24 * 60 * 60)
      end

      private

      sig { params(formula: Formula, tap: Tap).returns(T.nilable(Integer)) }
      def formula_last_version_update_timestamp(formula, tap:)
        stable_version = formula.stable&.version
        return if stable_version.nil?

        version_update_revision = find_version_update_revision(formula, stable_version)
        return if version_update_revision.nil?

        timestamp_for_revision(tap.path, version_update_revision)
      end
    end
  end
end
