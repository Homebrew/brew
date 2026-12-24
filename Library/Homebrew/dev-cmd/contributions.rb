# typed: strict
# frozen_string_literal: true

require "utils/text"

require "abstract_command"
require "digest"
require "json"
require "system_command"
require "tap"

module Homebrew
  module DevCmd
    class Contributions < AbstractCommand
      include SystemCommand::Mixin

      PRIMARY_REPOS = %w[
        Homebrew/brew
        Homebrew/homebrew-core
        Homebrew/homebrew-cask
      ].freeze
      CONTRIBUTION_TYPES = T.let({
        merged_pr_author:   "merged PRs authored",
        merged_pr_merger:   "PRs merged",
        merged_pr:          "qualifying merged PRs",
        approved_pr_review: "approved-review search matches",
        coauthor:           "co-authored commits",
      }.freeze, T::Hash[Symbol, String])
      MAINTAINER_CONTRIBUTION_TYPES = [:merged_pr_merger, :approved_pr_review, :closed_issue].freeze
      MAINTAINER_USER_RENAMES = T.let({ "branchvincent" => "branchv" }.freeze, T::Hash[String, String])
      MAX_RATE_LIMIT_RETRIES = 3
      SECONDARY_RATE_LIMIT_DELAY = 60
      MAX_PR_SEARCH = 100
      MAX_PR_AUTHOR_BATCH = 100
      MAX_SEARCH_RESULTS = 1000
      # https://docs.brew.sh/Homebrew-Governance#maintainer
      ACTIVITY_PERIOD_MONTHS = 3
      MAINTAINER_ACTIVITY_THRESHOLD = 40
      # https://docs.brew.sh/Homebrew-Governance#lead-maintainer
      LEAD_ACTIVITY_PERIODS = 4
      LEAD_ACTIVITY_REPOSITORIES = 2
      LEAD_REPOSITORY_ACTIVITY_THRESHOLD = 20
      MAX_CONTRIBUTIONS = 500
      QUALIFYING_CONTRIBUTION_TYPES = [:merged_pr, :approved_pr_review, :coauthor].freeze
      GIT_LOG_FIELD_SEPARATOR = "\x1f"
      GIT_LOG_RECORD_SEPARATOR = "\x1e"
      GIT_LOG_COMMIT_HASH_FORMAT = "%H"
      GIT_LOG_PARENT_HASHES_FORMAT = "%P"
      GIT_LOG_AUTHOR_NAME_FORMAT = "%an"
      GIT_LOG_AUTHOR_EMAIL_FORMAT = "%ae"
      GIT_LOG_COMMITTER_NAME_FORMAT = "%cn"
      GIT_LOG_COMMITTER_EMAIL_FORMAT = "%ce"
      GIT_LOG_COMMITTER_DATE_SHORT_FORMAT = "%cs"
      GIT_LOG_COMMIT_MESSAGE_FORMAT = "%B"
      GIT_LOG_FIELDS = T.let({
        commit_hash: 0, parent_hashes: 1, author_name: 2, author_email: 3,
        committer_name: 4, committer_email: 5, commit_message: 6
      }.freeze, T::Hash[Symbol, Integer])

      require "contributions/activity"
      require "contributions/reporting"
      include Reporting

      cmd_args do
        usage_banner "`contributions` [`--user=`] [`--repositories=`] [`--quarter=`] [`--from=`] [`--to=`] " \
                     "[`--csv`] [`--maintainer-report-csv`]"
        description <<~EOS
          Summarise contributions to Homebrew repositories.
        EOS
        comma_array "--user=",
                    description: "Specify a comma-separated list of GitHub usernames or email addresses to find " \
                                 "contributions from. Omitting this flag searches Homebrew maintainers and " \
                                 "requires access to the `Homebrew/maintainers` team. " \
                                 "With `--maintainer-report-csv`, only matching period-end Maintainers are included."
        comma_array "--repositories",
                    description: "Specify a comma-separated list of repositories to search. " \
                                 "All repositories must be under the same user or organisation. " \
                                 "Omitting this flag, or specifying `--repositories=primary`, searches only the " \
                                 "main repositories: `Homebrew/brew`, `Homebrew/homebrew-core`, " \
                                 "`Homebrew/homebrew-cask`."
        flag   "--organisation=", "--organization=", "--org=",
               description: "Specify the organisation to populate sources repositories from. " \
                            "Omitting this flag searches the Homebrew primary repositories."
        flag   "--team=",
               description: "Specify the team to populate users from. " \
                            "The first part of the team name will be used as the organisation."
        flag   "--quarter=",
               description: "Homebrew contributions quarter to search (1-4). " \
                            "Omitting this flag searches the past year. " \
                            "If `--from` or `--to` are set, they take precedence."
        flag   "--from=",
               description: "Date (ISO 8601 format) to start searching contributions. " \
                            "Omitting this flag searches the past year."
        flag   "--to=",
               description: "Date (ISO 8601 format) to stop searching contributions."
        switch "--csv",
               description: "Print a CSV of contributions across repositories over the time period."
        flag   "--maintainer-report-csv",
               description: "Print a CSV of Maintainer and Lead Maintainer activity criteria using fetched Git " \
                            "histories, verified GitHub approvals and issue closures for the Homebrew " \
                            "governance quarter, for example `--maintainer-report-csv=2026-2`. " \
                            "Alternatively, omit the value and set `--from` and `--to` for any reporting period. " \
                            "Also write it in the current directory as `brew-contributions-FROM-to-TO.csv`, or " \
                            "`brew-contributions-FROM-to-TO-USER.csv` when filtered with `--user`, beside a " \
                            "matching `.md` summary of activity in the latest completed and current quarters " \
                            "with each Maintainer's numerical gap. " \
                            "Only Maintainers listed at the end of that period are included. " \
                            "Activity checks use the latest completed governance quarter; " \
                            "role recommendations use up to four full quarters of reports. " \
                            "Counts are capped at 500 per repository and contribution type. " \
                            "Merge and approval checks stop once the activity thresholds are met. " \
                            "Historical reports using older criteria must be regenerated. Completed-period " \
                            "GitHub searches are cached in Homebrew's cache and removed by normal cache pruning. " \
                            "`YEAR-1` is December of the previous year through February, `YEAR-2` is March " \
                            "through May, `YEAR-3` is June through August and `YEAR-4` is September through " \
                            "November."
        comma_array "--maintainer-exempt=",
                    description: "GitHub usernames exempt from Maintainer inactivity removal, such as " \
                                 "Security Team members. Lead Maintainer activity requirements still apply."
        conflicts "--organisation", "--repositories"
        conflicts "--organisation", "--team"
        conflicts "--user", "--team"
        conflicts "--maintainer-report-csv", "--repositories"
        conflicts "--maintainer-report-csv", "--organisation"
        conflicts "--maintainer-report-csv", "--team"
        conflicts "--maintainer-report-csv", "--quarter"
      end
    end

    require_relative "contributions/report"
    require_relative "contributions/summary"
    require_relative "contributions/maintainers"
    require_relative "contributions/scan"
    require_relative "contributions/activity"
    require_relative "contributions/github"
    require_relative "contributions/git_log"
    require_relative "contributions/reports"
    require_relative "contributions/repositories"
    require_relative "contributions/pull_requests"
    require_relative "contributions/totals"
  end
end
