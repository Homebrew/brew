# typed: strict
# frozen_string_literal: true

require "contributions/summary"

module Homebrew
  module DevCmd
    class Contributions
      # CSV and Markdown views of collected maintainer activity.
      module Reporting
        extend T::Helpers

        requires_ancestor { Contributions }

        private

        sig { params(from: T.nilable(String), to: T.nilable(String)).returns(String) }
        def time_period(from:, to:)
          if from && to
            "between #{from} and #{to}"
          elsif from
            "after #{from}"
          elsif to
            "before #{to}"
          else
            "in all time"
          end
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

          exempt_usernames = (args.maintainer_exempt || []).map do |username|
            MAINTAINER_USER_RENAMES.fetch(username.downcase, username).downcase
          end.uniq
          unmatched_exempt = exempt_usernames - results.keys.map(&:downcase)
          if unmatched_exempt.present?
            opoo "Exempt usernames not listed in this maintainer report: #{Utils::Text.to_sentence(unmatched_exempt)}."
          end

          period_end = Date.iso8601(to)
          repository_totals = results.to_h do |user, repositories|
            [user.downcase, repositories.transform_values do |counts|
              contribution_count(counts.slice(*MAINTAINER_CONTRIBUTION_TYPES))
            end]
          end
          capped_users = results.filter_map do |user, repositories|
            capped = repositories.values.any? do |counts|
              counts.fetch(:reviews_skipped, 0).positive? || counts.fetch(:merges_skipped, 0).positive? ||
                counts.fetch(:unverified_merges, 0).positive? ||
                counts.slice(*MAINTAINER_CONTRIBUTION_TYPES).values.any? { |count| count >= MAX_CONTRIBUTIONS }
            end
            user.downcase if capped
          end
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
            lead_maintainer = lead_maintainers.key?(user.downcase)
            role = lead_maintainer ? "Lead Maintainer" : "Maintainer"
            user_activity = activity[user.downcase]
            potential_role = if user_activity
              potential_maintainer_role(user, role, maintainer_since_date:, period_end:, activity: user_activity,
                                        previous_reports:)
            end

            exempt = exempt_usernames.include?(user.downcase)
            if exempt && (potential_role == "None" || (potential_role.nil? && role == "Maintainer"))
              potential_role = "Maintainer"
            end

            capped = capped_users.include?(user.downcase)

            [
              user,
              user_names.fetch(user),
              maintainer_since,
              ([(period_end - maintainer_since_date).to_i, 0].max if maintainer_since_date),
              *PRIMARY_REPOS.flat_map do |repository|
                counts = user_repositories.fetch(repository)
                [*counts.values_at(*MAINTAINER_CONTRIBUTION_TYPES),
                 repository_totals.fetch(user.downcase).fetch(repository)]
              end,
              qualifying_total,
              user_activity&.fetch(0),
              user_activity&.fetch(1),
              exempt,
              capped,
              role,
              *(include_potential_role ? [potential_role] : []),
            ]
          end
          CSV.generate do |csv|
            csv << [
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
            rows.each { |row| csv << row }
          end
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
      end
    end
  end
end
