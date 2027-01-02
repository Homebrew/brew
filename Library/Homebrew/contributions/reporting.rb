# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      # CSV and Markdown views of collected maintainer activity.
      module Reporting
        extend T::Helpers

        requires_ancestor { Contributions }

        private

        sig { params(from: String, to: String).returns(String) }
        def time_period(from:, to:)
          "between #{from} and #{to}"
        end

        sig {
          params(
            results:                T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]],
            grand_totals:           T::Hash[String, T::Hash[Symbol, Integer]],
            user_names:             T::Hash[String, String],
            lead_maintainers:       T::Hash[String, T::Boolean],
            maintainer_since_dates: T::Hash[String, T.nilable(String)],
            from:                   String,
            to:                     String,
          ).returns(String)
        }
        def generate_maintainer_report_csv(results, grand_totals, user_names:, lead_maintainers:,
                                           maintainer_since_dates:, from:, to:)
          require "csv"

          exempt_usernames = exempt_maintainers(results.keys)

          period_end = Date.iso8601(to)
          repository_totals = results.to_h do |user, repositories|
            [user.downcase, repositories.transform_values do |counts|
              contribution_count(counts.slice(*MAINTAINER_CONTRIBUTION_TYPES))
            end]
          end
          capped_users = capped_maintainers(results)
          activity_end = activity_period_end(period_end)
          activity_start = activity_end.prev_month(ACTIVITY_PERIOD_MONTHS).iso8601
          activity = maintainer_activity_report(activity_start, activity_end.iso8601,
                                                current_report: [from, to, repository_totals, capped_users]) || {}
          previous_reports = previous_maintainer_reports(activity_start)
          # Activity-based recommendations require previous-period data.
          include_potential_role = (activity.present? && previous_reports.present?) || args.maintainer_exempt.present?
          rows = results.sort_by do |user, _|
            qualifying_total = contribution_count(grand_totals.fetch(user).slice(*MAINTAINER_CONTRIBUTION_TYPES))
            [-qualifying_total, user.downcase]
          end
          rows.map! do |user, user_repositories|
            grand_total = grand_totals.fetch(user)
            qualifying_total = contribution_count(grand_total.slice(*MAINTAINER_CONTRIBUTION_TYPES))
            maintainer_since = maintainer_since_dates.fetch(user)
            maintainer_since_date = Date.iso8601(maintainer_since) if maintainer_since
            username = user.downcase
            lead_maintainer = lead_maintainers.key?(username)
            role = lead_maintainer ? "Lead Maintainer" : "Maintainer"
            user_activity = activity[username]
            maintainer_activity, lead_activity = user_activity
            potential_role = if user_activity
              potential_maintainer_role(user, role, maintainer_since_date:, period_end:, activity: user_activity,
                                        previous_reports:)
            end

            exempt = exempt_usernames.include?(username)
            potential_role = exempt_maintainer_role(potential_role, role, exempt:)

            capped = capped_users.include?(username)

            [
              user,
              user_names.fetch(user),
              maintainer_since,
              ([(period_end - maintainer_since_date).to_i, 0].max if maintainer_since_date),
              *PRIMARY_REPOS.flat_map do |repository|
                counts = user_repositories.fetch(repository)
                [*counts.values_at(*MAINTAINER_CONTRIBUTION_TYPES),
                 repository_totals.fetch(username).fetch(repository)]
              end,
              qualifying_total,
              maintainer_activity,
              lead_activity,
              exempt,
              capped,
              role,
              *(include_potential_role ? [potential_role] : []),
            ]
          end
          CSV.generate do |csv|
            csv << maintainer_report_headers(include_potential_role:)
            rows.each { |row| csv << row }
          end
        end

        sig { params(potential_role: T.nilable(String), role: String, exempt: T::Boolean).returns(T.nilable(String)) }
        def exempt_maintainer_role(potential_role, role, exempt:)
          if exempt && (potential_role == "None" || (potential_role.nil? && role == "Maintainer"))
            return "Maintainer"
          end

          potential_role
        end

        sig { params(include_potential_role: T::Boolean).returns(T::Array[String]) }
        def maintainer_report_headers(include_potential_role:)
          [
            "username", "name", "since", "tenure days",
            *PRIMARY_REPOS.flat_map do |repository|
              repository = repository_name(repository)
              brew_repository = repository == "brew"
              [
                "#{repository} merged", brew_repository ? "brew first approvals" : "#{repository} approvals",
                "#{repository} issues closed", "#{repository} total"
              ]
            end,
            "total", "maintainer met", "lead met", "maintainer exempt", "capped", "role",
            *(include_potential_role ? ["potential new role"] : [])
          ]
        end

        sig { params(usernames: T::Array[String]).returns(T::Array[String]) }
        def exempt_maintainers(usernames)
          exempt_usernames = (args.maintainer_exempt || []).map do |username|
            MAINTAINER_USER_RENAMES.fetch(username.downcase, username).downcase
          end.uniq
          unmatched_exempt = exempt_usernames - usernames.map(&:downcase)
          if unmatched_exempt.present?
            opoo "Exempt usernames not listed in this maintainer report: #{Utils::Text.to_sentence(unmatched_exempt)}."
          end
          exempt_usernames
        end

        sig { params(totals: T::Hash[String, T::Hash[Symbol, Integer]]).returns(String) }
        def generate_csv(totals)
          require "csv"

          CSV.generate do |csv|
            csv << %w[username repo authored merged PRs reviews coauthored total]

            totals.sort_by { |_, counts| -contribution_count(counts.slice(*QUALIFYING_CONTRIBUTION_TYPES)) }
                  .each do |user, total|
              csv << [
                user, "all", *total.slice(*CONTRIBUTION_TYPES.keys).values,
                contribution_count(total.slice(*QUALIFYING_CONTRIBUTION_TYPES))
              ]
            end
          end
        end

        sig { params(repository: String).returns(String) }
        def repository_name(repository)
          repository.delete_prefix("Homebrew/").delete_prefix("homebrew-")
        end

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
          activity_summary_table(lead_activity, table, summary)
        end

        sig {
          params(lead_activity: T::Array[T.nilable(T::Boolean)], table: T::Array[String],
                 summary: T::Array[String])
            .returns(T::Array[String])
        }
        def activity_summary_table(lead_activity, table, summary)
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

        sig { params(results: T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]).returns(T::Array[String]) }
        def capped_maintainers(results)
          results.filter_map do |user, repositories|
            capped = repositories.values.any? do |counts|
              counts.fetch(:reviews_skipped, 0).positive? || counts.fetch(:merges_skipped, 0).positive? ||
                counts.fetch(:unverified_merges, 0).positive? ||
                counts.slice(*MAINTAINER_CONTRIBUTION_TYPES).values.any? { |count| count >= MAX_CONTRIBUTIONS }
            end
            user.downcase if capped
          end
        end
      end
    end
  end
end
