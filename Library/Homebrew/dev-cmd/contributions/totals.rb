# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      private

      sig { params(results: T::Hash[String, T::Hash[Symbol, Integer]]).returns(T::Hash[Symbol, Integer]) }
      def total(results)
        totals = {}

        results.each_value do |counts|
          counts.each do |kind, count|
            totals[kind] ||= 0
            totals[kind] += count
          end
        end

        totals
      end

      sig { params(contributions: T::Hash[Symbol, Integer]).returns(Integer) }
      def contribution_count(contributions)
        contributions.values.sum
      end

      sig { params(repositories: T::Hash[String, T::Hash[Symbol, Integer]]).returns(T::Boolean) }
      def lead_activity_met?(repositories)
        repositories.count do |_, counts|
          contribution_count(counts.slice(*QUALIFYING_CONTRIBUTION_TYPES)) >= LEAD_REPOSITORY_ACTIVITY_THRESHOLD
        end >= LEAD_ACTIVITY_REPOSITORIES
      end

      sig { params(totals: T::Array[Integer]).returns([T::Boolean, T::Boolean]) }
      def activity_met(totals)
        [totals.sum >= MAINTAINER_ACTIVITY_THRESHOLD,
         totals.count { |total| total >= LEAD_REPOSITORY_ACTIVITY_THRESHOLD } >= LEAD_ACTIVITY_REPOSITORIES]
      end

      sig { params(period_end: Date).returns(Date) }
      def activity_period_end(period_end)
        Date.new(period_end.year, period_end.month, 1).prev_month(period_end.month % ACTIVITY_PERIOD_MONTHS)
      end

      sig { params(quarter: Integer, current_year: Integer).returns([String, String]) }
      def reporting_quarter_dates(quarter, current_year = Date.today.year)
        # These aren't standard quarterly dates. We've chosen our own so that we
        # can use recent maintainer activity stats as part of checking
        # eligibility for expensed attendance at the AGM in February each year.
        last_year = current_year - 1
        dates = {
          1 => [Date.new(last_year, 12, 1).iso8601, Date.new(current_year, 3, 1).iso8601],
          2 => [Date.new(current_year, 3, 1).iso8601, Date.new(current_year,  6, 1).iso8601],
          3 => [Date.new(current_year, 6, 1).iso8601, Date.new(current_year,  9, 1).iso8601],
          4 => [Date.new(current_year, 9, 1).iso8601, Date.new(current_year, 12, 1).iso8601],
        }
        dates.fetch(quarter)
      end
    end
  end
end
