# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig {
        params(
          repositories: T::Array[String],
          results: T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]],
          github_users: T::Hash[String, T.nilable(String)],
          git_merged_pull_requests: T::Hash[String, T::Hash[String, T::Set[String]]],
          from: String, to: String, skip_reviews_if_lead_met: T::Boolean, progress: T::Boolean
        ).returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]])
      }
      def scan_maintainer_contributions(repositories, results, github_users, git_merged_pull_requests, from:, to:,
                                        skip_reviews_if_lead_met:, progress:)
        each_maintainer_repository(github_users, repositories) do |user, github_user, repository|
          merged_pull_requests = git_merged_pull_requests.fetch(user).fetch(repository)
          next if merged_pull_requests.empty?

          $stderr.puts "Excluding self-merges for #{user} in #{repository}..." if progress
          counts = results.fetch(user).fetch(repository)
          verify_merges(repository, github_user, merged_pull_requests, counts, to:, skip_reviews_if_lead_met:)
        end

        count_issue_closures(repositories, github_users, results, from:, to:, progress:)

        each_maintainer_repository(github_users, repositories) do |user, github_user, repository|
          user_results = results.fetch(user)
          counts = user_results.fetch(repository)
          reviews_complete = -> { skip_reviews_if_lead_met && review_checks_complete?(user_results, repository) }
          page = 1
          until reviews_complete.call
            $stderr.puts "Querying PR approvals for #{user} in #{repository}..." if progress && page == 1
            numbers, incomplete, total_count = review_candidates(repository, github_user, page, from:, to:)
            numbers.each do |number|
              next if git_merged_pull_requests.fetch(user).fetch(repository).include?(number.to_s)
              next unless approved_pull_request?(repository, number, github_user, from:, to:)

              increment_contribution_count(counts, :approved_pr_review)
              break if reviews_complete.call
            end
            break if reviews_complete.call
            break if counts.fetch(:approved_pr_review) >= MAX_CONTRIBUTIONS

            check_review_search(user, repository, page, total_count, incomplete:)
            break if page * MAX_PR_SEARCH >= total_count

            page += 1
          end
          counts[:reviews_skipped] = 1 if reviews_complete.call
        end

        verify_activity_assessments(results)
        results
      end

      sig { params(repository: String, number: Integer, user: String, from: String, to: String).returns(T::Boolean) }
      def approved_pull_request?(repository, number, user, from:, to:)
        activity = cached_github_request(Hash, "merged-pr-activity", repository, number.to_s, to:) do
          pull_request_activity(repository, number)
        end
        !!(activity.fetch("merged_at") >= "#{from}T00:00:00Z" &&
          activity.fetch("merged_at") < "#{to}T00:00:00Z" && activity.fetch("approvers").include?(user.downcase))
      end

      sig { params(repository: String, from: String, to: String).returns(T::Hash[String, Integer]) }
      def closed_issue_counts(repository, from:, to:)
        cached_github_request(Hash, "separate-issue-closures", repository, from, to, to:) do
          issue_closures(repository, from:, to:)
        end
      end

      private

      sig {
        params(user: String, repository: String, page: Integer, total_count: Integer,
               incomplete: T.nilable(T::Boolean))
          .void
      }
      def check_review_search(user, repository, page, total_count, incomplete:)
        return if !incomplete && (page * MAX_PR_SEARCH < MAX_SEARCH_RESULTS || page * MAX_PR_SEARCH >= total_count)

        odie "Incomplete review search for #{user} in #{repository}.\nUse a shorter reporting period."
      end

      sig {
        params(
          repositories: T::Array[String],
          github_users: T::Hash[String, T.nilable(String)],
          results:      T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]],
          from:         String,
          to:           String,
          progress:     T::Boolean,
        ).void
      }
      def count_issue_closures(repositories, github_users, results, from:, to:, progress:)
        repositories.each do |repository|
          $stderr.puts "Querying issue closures in #{repository}..." if progress
          closures = closed_issue_counts(repository, from:, to:)
          github_users.each do |user, github_user|
            next if github_user.nil?

            results.fetch(user).fetch(repository)[:closed_issue] =
              [closures.fetch(github_user.downcase, 0), MAX_CONTRIBUTIONS].min
          end
        end
      end

      sig { params(results: T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]).void }
      def verify_activity_assessments(results)
        results.each do |user, user_results|
          assessments = [false, true].freeze.map do |include_unverified|
            activity_met(user_results.values.map do |counts|
              contribution_count(counts.slice(*MAINTAINER_CONTRIBUTION_TYPES)) +
                (include_unverified ? counts.fetch(:unverified_merges, 0) : 0)
            end)
          end
          next if assessments.uniq.one?

          odie "#{user}: unavailable PRs could change the activity assessment."
        end
      end

      sig {
        params(repository: String, github_user: String, merged_pull_requests: T::Set[String],
               counts: T::Hash[Symbol, Integer], to: String, skip_reviews_if_lead_met: T::Boolean)
          .void
      }
      def verify_merges(repository, github_user, merged_pull_requests, counts, to:, skip_reviews_if_lead_met:)
        verified_merges = Set.new
        numbers = merged_pull_requests.sort_by(&:to_i)
        numbers.each_slice(MAX_PR_AUTHOR_BATCH) do |batch|
          authors = pull_request_authors(repository, batch, to:)
          batch.each do |number|
            author = authors.fetch(number)
            if author.nil?
              counts[:unverified_merges] = counts.fetch(:unverified_merges, 0) + 1
              next
            end
            next if author.casecmp?(github_user)

            verified_merges << number
          end
          limit = skip_reviews_if_lead_met ? MAINTAINER_ACTIVITY_THRESHOLD : MAX_CONTRIBUTIONS
          next if verified_merges.length < limit

          counts[:merges_skipped] = 1 if batch.last != numbers.last
          break
        end
        merged_pull_requests.replace(verified_merges)
        counts[:merged_pr_merger] = [verified_merges.length, MAX_CONTRIBUTIONS].min
      end

      sig { params(counts: T::Hash[Symbol, Integer], type: Symbol).void }
      def increment_contribution_count(counts, type)
        count = counts.fetch(type)
        counts[type] = count + 1 if count < MAX_CONTRIBUTIONS
      end
    end
  end
end
