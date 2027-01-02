# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig {
        params(from: String)
          .returns(T::Array[T::Hash[String, [T::Boolean, T::Boolean]]])
      }
      def previous_maintainer_reports(from)
        reports = T.let([], T::Array[T::Hash[String, [T::Boolean, T::Boolean]]])
        period_end = Date.iso8601(from)
        (LEAD_ACTIVITY_PERIODS - 1).times do
          period_start = period_end.prev_month(ACTIVITY_PERIOD_MONTHS)
          path = Pathname("brew-contributions-#{period_start.iso8601}-to-#{period_end.iso8601}.csv")
          report = maintainer_activity_report(period_start.iso8601, period_end.iso8601)
          if report.nil?
            if reports.empty?
              opoo "Could not find #{path}; omitting the potential new role column."
            else
              opoo "Could not find #{path}; Lead Maintainer promotion data is incomplete."
            end
            break
          end

          reports << report
          period_end = period_start
        end
        reports
      end

      sig {
        params(
          from:           String,
          to:             String,
          current_report: T.nilable([String, String, T::Hash[String, T::Hash[String, Integer]], T::Array[String]]),
        ).returns(T.nilable(T::Hash[String, [T::Boolean, T::Boolean]]))
      }
      def maintainer_activity_report(from, to, current_report: nil)
        maintainer_activity_totals(from, to, current_report:)&.transform_values do |totals, _capped|
          activity_met(totals.values)
        end
      end

      # Returns each user's per-repository totals and whether any contributing report capped their counts.
      sig {
        params(
          from:           String,
          to:             String,
          current_report: T.nilable([String, String, T::Hash[String, T::Hash[String, Integer]], T::Array[String]]),
        ).returns(T.nilable(T::Hash[String, [T::Hash[String, Integer], T::Boolean]]))
      }
      def maintainer_activity_totals(from, to, current_report: nil)
        require "csv"

        reports = T.let([], T::Array[T::Hash[String, T::Hash[String, Integer]]])
        capped_users = T.let([], T::Array[String])
        while from < to
          if current_report && current_report[0] == from && current_report[1] <= to
            reports << current_report[2]
            capped_users.concat(current_report[3])
            from = current_report[1]
            next
          end

          report = latest_activity_report(from, to)
          return unless report

          report_to, path = report

          totals = T.let({}, T::Hash[String, T::Hash[String, Integer]])
          CSV.foreach(path, headers: true) do |row|
            next unless row.is_a?(CSV::Row)

            unless row.headers.include?("brew first approvals")
              opoo "#{path} uses obsolete activity criteria; regenerate it before assessing roles."
              return nil
            end

            username = row["username"]
            next unless username.is_a?(String)

            totals[username.downcase] = PRIMARY_REPOS.to_h do |repository|
              [repository, Integer(row.fetch("#{repository_name(repository)} total"))]
            end
            capped_users << username.downcase if row["capped"] == "true"
          end
          reports << totals
          from = report_to
        end
        reports.fetch(0).keys.intersection(*reports.drop(1).map(&:keys)).to_h do |user|
          user_totals = PRIMARY_REPOS.to_h do |repository|
            [repository, reports.sum { |report| report.fetch(user).fetch(repository) }]
          end
          [user, [user_totals, capped_users.include?(user)]]
        end
      end

      sig {
        params(
          user:                  String,
          role:                  String,
          maintainer_since_date: T.nilable(Date),
          period_end:            Date,
          activity:              [T::Boolean, T::Boolean],
          previous_reports:      T::Array[T::Hash[String, [T::Boolean, T::Boolean]]],
        ).returns(T.nilable(String))
      }
      def potential_maintainer_role(user, role, maintainer_since_date:, period_end:, activity:, previous_reports:)
        maintainer_activity_met, lead_activity_met = activity
        previous_activity = previous_reports.first&.[](user.downcase)
        return if previous_activity.nil?

        return "None" if !maintainer_activity_met && !previous_activity.fetch(0)

        if role == "Lead Maintainer"
          return "Maintainer" if !lead_activity_met && !previous_activity.fetch(1)

          return role
        end

        return role if maintainer_since_date.nil? || maintainer_since_date > period_end.prev_year(3)
        return role unless lead_activity_met

        previous_lead_activity = previous_reports.map { |report| report[user.downcase]&.fetch(1) }
        return if incomplete_lead_history?(previous_lead_activity)

        previous_lead_activity.all?(true) ? "Lead Maintainer" : role
      end

      private

      sig { params(from: String, to: String).returns(T.nilable([String, String])) }
      def latest_activity_report(from, to)
        Dir["brew-contributions-#{from}-to-*.csv"].filter_map do |file|
          date = file[/\Abrew-contributions-\d{4}-\d{2}-\d{2}-to-(\d{4}-\d{2}-\d{2})\.csv\z/, 1]
          [date, file] if date && date > from && date <= to
        end.max
      end

      sig { params(previous_lead_activity: T::Array[T.nilable(T::Boolean)]).returns(T::Boolean) }
      def incomplete_lead_history?(previous_lead_activity)
        previous_lead_activity.length < LEAD_ACTIVITY_PERIODS - 1 || previous_lead_activity.any?(&:nil?)
      end
    end
  end
end
