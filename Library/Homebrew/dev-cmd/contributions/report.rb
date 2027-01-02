# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig { override.void }
      def run
        args = self.args
        maintainer_report_csv = args.maintainer_report_csv
        if args.maintainer_exempt && !maintainer_report_csv
          odie "`--maintainer-exempt` requires `--maintainer-report-csv`."
        end
        requested_users = self.requested_users

        odie "Cannot get contributions as `$HOMEBREW_NO_GITHUB_API` is set!" if Homebrew::EnvConfig.no_github_api?
        Utils::GemSetup.install_bundler_gems!(groups: ["contributions"]) if args.csv? || maintainer_report_csv

        from, to = report_dates
        require "utils/github"

        organisation, users = report_users(requested_users)
        user_names = users.to_h { |user| [user, user] }

        organisation, repositories = report_repositories(organisation, from, to)
        repository_refs = prepare_contribution_repositories(repositories, required: maintainer_report_csv.present?)

        lead_maintainers = T.let({}, T::Hash[String, T::Boolean])
        maintainer_since_dates = T.let({}, T::Hash[String, T.nilable(String)])
        if maintainer_report_csv
          user_names, lead_maintainers, maintainer_since_dates = maintainer_report_users(repository_refs, to)
        end

        results = scan_contributions(
          organisation, repositories, repository_refs, user_names, from:, to:,
          skip_reviews_if_lead_met: maintainer_report_csv.present?,
          progress:                 maintainer_report_csv.present? || args.verbose?
        )
        grand_totals = results.transform_values { |user_results| total(user_results) }

        if maintainer_report_csv
          csv = generate_maintainer_report_csv(
            results, grand_totals, user_names:, lead_maintainers:, maintainer_since_dates:, from:, to:
          )
          filename = "brew-contributions-#{from}-to-#{to}"
          if requested_users.present?
            selected_users = user_names.keys.map(&:downcase).sort.join("-")
            filename += "-#{selected_users}"
          end
          File.write("#{filename}.csv", csv)
          File.write("#{filename}.md", generate_maintainer_report_summary(csv, from, to))
          puts csv
          return
        end

        user_names.each_key do |username|
          print_contributions(username, grand_totals.fetch(username), from:, to:)
        end

        return unless args.csv?

        $stderr.puts
        puts generate_csv(grand_totals)
      end

      private

      sig { params(organisation: T.nilable(String), from: String, to: String).returns([String, T::Array[String]]) }
      def report_repositories(organisation, from, to)
        repositories = if args.maintainer_report_csv
          organisation = "Homebrew"
          PRIMARY_REPOS
        elsif (org = organisation.presence) || (org = args.organisation.presence)
          organisation = org
          puts "Getting repositories for #{organisation}..." if args.verbose?
          GitHub.organisation_repositories(organisation, from, to, args.verbose?)
        elsif (repos = args.repositories.presence) && repos != ["primary"]
          organisations = repos.map { |repository| repository.split("/").first }.uniq
          odie "All repositories must be under the same user or organisation!" if organisations.length > 1

          repos
        else
          PRIMARY_REPOS
        end
        organisation ||= repositories.fetch(0).split("/").fetch(0)
        [organisation, repositories]
      end

      sig { returns(T::Array[String]) }
      def requested_users
        requested_users = args.user || []
        odie "`--user` must not contain empty values." if requested_users.compact.length != requested_users.length
        requested_users
      end

      sig { params(requested_users: T::Array[String]).returns([T.nilable(String), T::Array[String]]) }
      def report_users(requested_users)
        organisation = T.let(nil, T.nilable(String))
        users = if args.maintainer_report_csv
          []
        elsif (team = args.team.presence)
          team_sections = team.split("/")
          organisation = team_sections.first.presence
          team_name = team_sections.last.presence
          if team_sections.length != 2 || organisation.nil? || team_name.nil?
            odie "Team must be in the format `organisation/team`!"
          end

          puts "Getting members for #{organisation}/#{team_name}..." if args.verbose?
          GitHub.members_by_team(organisation, team_name).keys
        elsif requested_users.present?
          requested_users
        else
          puts "Getting members for Homebrew/maintainers..." if args.verbose?
          GitHub.members_by_team("Homebrew", "maintainers").keys
        end
        [organisation, users]
      end
    end
  end
end
