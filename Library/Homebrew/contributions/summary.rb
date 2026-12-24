# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      module Reporting
        private

        sig { params(csv: String, from: String, to: String).returns(String) }
        def generate_maintainer_report_summary(csv, from, to)
          require "csv"

          rows = CSV.parse(csv, headers: true).filter_map { |row| row.to_h if row.is_a?(CSV::Row) }
          repository_totals = rows.to_h do |row|
            [row.fetch("username").downcase, PRIMARY_REPOS.to_h do |repository|
              [repository, Integer(row.fetch("#{repository_name(repository)} total"))]
            end]
          end
          capped_users = rows.filter_map { |row| row.fetch("username").downcase if row["capped"] == "true" }
          current_report = [from, to, repository_totals, capped_users]
          period_end = Date.iso8601(to)
          activity_end = activity_period_end(period_end)
          activity_start = activity_end.prev_month(ACTIVITY_PERIOD_MONTHS)
          period_summary = summary_period(Date.iso8601(from), period_end)
          summary = [
            "## Maintainer contribution summary",
            "",
            "Contribution counts cover #{period_summary}.",
            "",
            "### Latest completed quarter: #{summary_period(activity_start, activity_end)}",
            "",
            *maintainer_activity_summary(
              rows, maintainer_activity_totals(activity_start.iso8601, activity_end.iso8601, current_report:)
            ),
          ]
          if activity_end < period_end
            activity_period = summary_period(activity_end, activity_end.next_month(ACTIVITY_PERIOD_MONTHS))
            summary += [
              "",
              "### Current quarter: #{activity_period}",
              "",
              "Progress through #{period_end.prev_day.iso8601}; the quarter is still in progress.",
              "",
              *maintainer_activity_summary(rows,
                                           maintainer_activity_totals(activity_end.iso8601, to, current_report:)),
            ]
          end
          summary += [
            "",
            "Maintainer activity requires #{MAINTAINER_ACTIVITY_THRESHOLD} meaningful maintainer contributions per " \
            "quarter. Lead activity requires at least #{LEAD_REPOSITORY_ACTIVITY_THRESHOLD} in " \
            "#{LEAD_ACTIVITY_REPOSITORIES} repositories. Counts in `capped` rows are lower bounds. " \
            "Exemptions retain Maintainer status but don't waive Lead Maintainer requirements. " \
            "Role changes also consider the other " \
            "[governance criteria](https://docs.brew.sh/Homebrew-Governance).",
          ]
          "#{summary.join("\n")}\n"
        end

        sig {
          params(
            rows:   T::Array[T::Hash[String, T.nilable(String)]],
            totals: T.nilable(T::Hash[String, [T::Hash[String, Integer], T::Boolean]]),
          ).returns(T::Array[String])
        }
        def maintainer_activity_summary(rows, totals)
          return ["Activity is unknown without contiguous reports for this period."] if totals.nil?

          maintainer_activity = []
          lead_activity = []
          exempt = []
          table = []
          rows.each do |row|
            username = row.fetch("username").to_s
            user_totals, capped = totals[username.downcase]
            maintainer_met, lead_met = activity_met(user_totals.values) if user_totals
            # An exemption only changes the outcome for Maintainers below the threshold.
            maintainer_exempt = row["maintainer exempt"] == "true" && !maintainer_met
            if maintainer_exempt
              exempt << username
            else
              maintainer_activity << maintainer_met
            end
            lead_maintainer = row["role"] == "Lead Maintainer"
            lead_activity << lead_met if lead_maintainer
            maintainer_below = !maintainer_exempt && !maintainer_met
            lead_below = lead_maintainer && !lead_met
            next if !maintainer_below && !lead_below

            cells = if user_totals
              activity_cells(user_totals, maintainer_below, lead_below, capped)
            else
              [*Array.new(PRIMARY_REPOS.length + 1, "unknown"), "Incomplete history"]
            end
            table << "| #{[username, *cells].join(" | ")} |"
          end

          exempt_note = exempt.any? ? "; exempt: #{exempt.join(", ")}" : ""
          summary = [
            "- Maintainer activity: **#{maintainer_activity.count(true)}/#{maintainer_activity.length} met**; " \
            "#{maintainer_activity.count(nil)} unknown#{exempt_note}.",
          ]
          unless lead_activity.empty?
            summary << "- Lead activity (Lead Maintainers): **#{lead_activity.count(true)}/#{lead_activity.length} " \
                       "met**; #{lead_activity.count(nil)} unknown."
          end
          return summary if table.empty?

          repositories = PRIMARY_REPOS.map { |repository| repository_name(repository).capitalize }
          table_separator = " ---: |" * (repositories.length + 1)
          summary + [
            "",
            "| Maintainer | #{repositories.join(" | ")} | Total | Numerical gap |",
            "| --- |#{table_separator} --- |",
            *table,
          ]
        end

        sig {
          params(user_totals: T::Hash[String, Integer], maintainer_below: T::Boolean, lead_below: T::Boolean,
                 capped: T.nilable(T::Boolean))
            .returns(T::Array[T.any(String, Integer)])
        }
        def activity_cells(user_totals, maintainer_below, lead_below, capped)
          gaps = []
          if maintainer_below
            remaining = MAINTAINER_ACTIVITY_THRESHOLD - user_totals.values.sum
            gaps << "#{remaining} more for Maintainer activity"
          end
          if lead_below
            below = user_totals.filter_map do |repository, total|
              next if total >= LEAD_REPOSITORY_ACTIVITY_THRESHOLD

              remaining = LEAD_REPOSITORY_ACTIVITY_THRESHOLD - total
              "#{repository_name(repository)}: #{remaining} more"
            end
            needed = LEAD_ACTIVITY_REPOSITORIES - (user_totals.length - below.length)
            repository_label = Utils.pluralize("repositor", needed, plural: "ies", singular: "y")
            gaps << "Lead: reach #{LEAD_REPOSITORY_ACTIVITY_THRESHOLD} in #{needed} more " \
                    "#{repository_label} (#{below.join(", ")})"
          end
          gaps << "capped counts are lower bounds" if capped
          [*user_totals.values, user_totals.values.sum, gaps.join("; ")]
        end

        sig { params(from: Date, to: Date).returns(String) }
        def summary_period(from, to)
          "#{from.iso8601} through #{to.prev_day.iso8601}"
        end
      end
    end
  end
end
