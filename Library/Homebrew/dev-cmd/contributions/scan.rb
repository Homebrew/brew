# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig {
        params(
          organisation:             String,
          repositories:             T::Array[String],
          repository_refs:          T::Hash[String, [Pathname, String]],
          users:                    T::Hash[String, String],
          from:                     String,
          to:                       String,
          skip_reviews_if_lead_met: T::Boolean,
          progress:                 T::Boolean,
        ).returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]])
      }
      def scan_contributions(organisation, repositories, repository_refs, users, from:, to:,
                             skip_reviews_if_lead_met:, progress:)
        results = users.transform_values do
          repositories.to_h { |repository| [repository, empty_contribution_counts] }
        end

        require "utils/github"
        github_users = users.keys.to_h { |user| [user, github_username_for(user, to:)] }
        github_identities = github_identities_by_user(github_users, to:)
        git_authored_pull_requests, git_merged_pull_requests, git_merger_pull_requests = Array.new(3) do
          users.transform_values { repositories.to_h { |repository| [repository, Set.new] } }
        end
        git_log_format_fields = [
          GIT_LOG_COMMIT_HASH_FORMAT, GIT_LOG_PARENT_HASHES_FORMAT, GIT_LOG_AUTHOR_NAME_FORMAT,
          GIT_LOG_AUTHOR_EMAIL_FORMAT, GIT_LOG_COMMITTER_NAME_FORMAT, GIT_LOG_COMMITTER_EMAIL_FORMAT,
          GIT_LOG_COMMIT_MESSAGE_FORMAT
        ]
        git_log_format = git_log_format_fields.join(GIT_LOG_FIELD_SEPARATOR) + GIT_LOG_RECORD_SEPARATOR
        range_end = Date.iso8601(to).prev_day.iso8601
        repository_refs.each do |repository, (repository_path, ref)|
          require "utils/git"
          # Git includes commits made exactly at `--before`, so stop at the last second of the period.
          output = Utils.safe_popen_read(
            Utils::Git.git, "-C", repository_path, "log", ref,
            "--since=#{from}T00:00:00Z", "--before=#{range_end}T23:59:59Z", "--format=#{git_log_format}"
          )
          authored_pull_requests, merged_pull_requests, merger_pull_requests = Array.new(3) do
            users.transform_values { Set.new }
          end
          parse_git_log(output, users, github_identities:, authored_pull_requests:, merged_pull_requests:,
                        merger_pull_requests:)
            .each do |user, counts|
            results.fetch(user)[repository] = counts
            git_authored_pull_requests.fetch(user)[repository] = authored_pull_requests.fetch(user)
            git_merged_pull_requests.fetch(user)[repository] = merged_pull_requests.fetch(user)
            git_merger_pull_requests.fetch(user)[repository] = merger_pull_requests.fetch(user)
          end
        end

        if args.maintainer_report_csv
          retain_maintainer_counts!(results)
          return scan_maintainer_contributions(repositories, results, github_users, git_merger_pull_requests,
                                               from:, to:, skip_reviews_if_lead_met:, progress:)
        end

        merged_range = "#{from}..#{range_end}"
        github_users.compact.each do |user, github_user|
          merged_pull_requests = search_merged_prs(organisation, github_user, merged_range, to:)
          user_results = results.fetch(user)
          capped = record_repository_merges(
            merged_pull_requests, repositories, user_results,
            git_authored_pull_requests.fetch(user), git_merged_pull_requests.fetch(user)
          )
          next if !skip_reviews_if_lead_met || !capped

          each_repository_below_threshold(user_results) do |repository, repository_counts|
            $stderr.puts "Querying merged-PR search for #{user} in #{repository}..." if progress
            repository_pull_requests = search_merged_prs(repository, github_user, merged_range, to:, repo: true)
            record_merged_pull_requests(repository_pull_requests, repository_counts,
                                        git_authored_pull_requests.fetch(user).fetch(repository),
                                        git_merged_pull_requests.fetch(user).fetch(repository))
          end
        end

        scan_approved_reviews(organisation, repositories, github_users, results, from:, to:, range_end:,
                               skip_reviews_if_lead_met:, progress:)
        results
      end

      private

      sig {
        params(merged_pull_requests: T::Array[T::Hash[String, T.untyped]], repositories: T::Array[String],
               user_results: T::Hash[String, T::Hash[Symbol, Integer]], authored: T::Hash[String, T::Set[String]],
               merged: T::Hash[String, T::Set[String]])
          .returns(T::Boolean)
      }
      def record_repository_merges(merged_pull_requests, repositories, user_results, authored, merged)
        capped = merged_pull_requests.length >= MAX_PR_SEARCH
        user_results.fetch(repositories.fetch(0))[:merged_pr_author_hit_cap] = 1 if capped
        by_repository = merged_pull_requests.group_by do |pr|
          pr.fetch("repository_url").to_s.delete_prefix("#{GitHub::API_URL}/repos/")
        end
        repositories.each do |repository|
          record_merged_pull_requests(by_repository.fetch(repository, []), user_results.fetch(repository),
                                      authored.fetch(repository),
                                      merged.fetch(repository))
        end
        capped
      end

      sig {
        params(github_users: T::Hash[String, T.nilable(String)], to: String)
          .returns(T::Hash[String, T::Array[String]])
      }
      def github_identities_by_user(github_users, to:)
        # Usernames, real names and public emails, so commits under a maintainer's Git identity are matched.
        github_users.filter_map do |user, github_user|
          [user, github_identities_for_username(github_user, to:)] if github_user
        end.to_h
      end

      sig { params(results: T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]).void }
      def retain_maintainer_counts!(results)
        results.each_value do |user_results|
          user_results.transform_values! do |counts|
            MAINTAINER_CONTRIBUTION_TYPES.to_h { |type| [type, counts.fetch(type, 0)] }
          end
        end
      end

      sig {
        params(
          organisation: String, repositories: T::Array[String], github_users: T::Hash[String, T.nilable(String)],
          results: T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]],
          from: String, to: String, range_end: String, skip_reviews_if_lead_met: T::Boolean, progress: T::Boolean
        ).void
      }
      def scan_approved_reviews(organisation, repositories, github_users, results, from:, to:, range_end:,
                                skip_reviews_if_lead_met:, progress:)
        review_users = github_users.compact
        review_users.reject! { |user, _| lead_activity_met?(results.fetch(user)) } if skip_reviews_if_lead_met
        review_users.each.with_index(1) do |(user, github_user), index|
          if progress
            $stderr.puts "Querying approved-review search for #{user} (#{index}/#{review_users.length})..."
          end
          approved_reviews = cached_github_request(Array, "approved", organisation, github_user, from, range_end,
                                                   to:) do
            GitHub.search_approved_pull_requests_in_user_or_organisation(organisation, github_user,
                                                                         from:, to: range_end)
          end
          capped_reviews = approved_reviews.length >= MAX_PR_SEARCH
          results.fetch(user).fetch(repositories.fetch(0))[:approved_pr_review_hit_cap] = 1 if capped_reviews
          approved_reviews.each do |pull_request|
            repository = pull_request.fetch("repository_url").delete_prefix("#{GitHub::API_URL}/repos/")
            next unless repositories.include?(repository)

            increment_contribution_count(results.fetch(user).fetch(repository), :approved_pr_review)
          end
          next if !skip_reviews_if_lead_met || !capped_reviews

          each_repository_below_threshold(results.fetch(user)) do |repository, repository_counts|
            $stderr.puts "Querying approved-review search for #{user} in #{repository}..." if progress
            repository_reviews = cached_github_request(Array, "approved", repository, github_user,
                                                       from, range_end, to:) do
              GitHub.search_issues("", is: "pr", review: "approved", repo: repository, reviewed_by: github_user,
                                   from:, to: range_end)
            end
            repository_counts[:approved_pr_review] = repository_reviews.length
          end
        end
      end
    end
  end
end
