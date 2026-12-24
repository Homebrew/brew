# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      private

      sig {
        params(repository: String, batch: T::Array[String], to: String)
          .returns(T::Hash[String, T.nilable(String)])
      }
      def pull_request_authors(repository, batch, to:)
        requests = cached_github_request(Hash, "pull-request-authors", repository, *batch, to:) do
          owner, name = repository.split("/", 2)
          pull_request_fields = batch.map do |number|
            "pr#{number}: pullRequest(number: #{number}) { author { login } }"
          end.join(" ")
          query = <<~GRAPHQL
            query($owner: String!, $name: String!) {
              repository(owner: $owner, name: $name) {
                #{pull_request_fields}
              }
            }
          GRAPHQL
          response = GitHub::API.open_graphql(query, variables: { owner:, name: }, raise_errors: false)
          errors = response.fetch("errors", []).reject do |error|
            error["type"] == "NOT_FOUND" &&
              batch.any? { |number| error["path"] == ["repository", "pr#{number}"] }
          end
          raise GitHub::API::Error, errors.map { |error| error.fetch("message") }.join("\n") if errors.present?

          response.fetch("data").fetch("repository")
        end
        batch.to_h { |number| [number, requests.fetch("pr#{number}")&.dig("author", "login")] }
      end

      sig {
        params(repository: String, github_user: String, page: Integer, from: String, to: String)
          .returns([T::Array[Integer], T.nilable(T::Boolean), Integer])
      }
      def review_candidates(repository, github_user, page, from:, to:)
        matches = cached_github_request(Hash, "merged-review-candidates", repository, github_user, from, to,
                                        page.to_s, to:) do
          uri = GitHub.url_to("search", "issues")
          range_end = Date.iso8601(to).prev_day.iso8601
          search_query = GitHub.search_query_string("-author:#{github_user}", is: "merged", repo: repository,
                                                   reviewed_by: github_user,
                                                   merged: "#{from}..#{range_end}")
          uri.query = "#{search_query}&page=#{page}"
          GitHub::API.open_rest(uri)
        end
        numbers = matches.fetch("items").map { |pr| pr.fetch("number") }
        [numbers, matches["incomplete_results"], matches.fetch("total_count")]
      end

      sig {
        params(
          pull_requests: T::Array[T::Hash[String, T.anything]], counts: T::Hash[Symbol, Integer],

          authored_pull_requests: T::Set[String],
          merged_pull_requests:   T::Set[String]
        ).void
      }
      def record_merged_pull_requests(pull_requests, counts, authored_pull_requests, merged_pull_requests)
        pull_requests.each do |pull_request|
          number = pull_request["number"]
          case number
          when Integer
            authored_pull_requests << number.to_s
            merged_pull_requests << number.to_s
          end
        end
        unless authored_pull_requests.empty?
          counts[:merged_pr_author] = [authored_pull_requests.length, MAX_CONTRIBUTIONS].min
        end
        return if merged_pull_requests.empty?

        counts[:merged_pr] = [merged_pull_requests.length, MAX_CONTRIBUTIONS].min
      end

      sig {
        params(repositories: T::Hash[String, T::Hash[Symbol, Integer]], repository: String).returns(T::Boolean)
      }
      def review_checks_complete?(repositories, repository)
        repository_totals = repositories.transform_values do |counts|
          contribution_count(counts.slice(*MAINTAINER_CONTRIBUTION_TYPES))
        end
        _, lead_met = activity_met(repository_totals.values)
        lead_met ||
          (repository_totals.fetch(repository) >= LEAD_REPOSITORY_ACTIVITY_THRESHOLD &&
           repository_totals.values.sum >= MAINTAINER_ACTIVITY_THRESHOLD)
      end
    end
  end
end
