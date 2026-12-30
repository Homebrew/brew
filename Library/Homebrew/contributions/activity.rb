# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      private

      sig { params(repository: String, from: String, to: String).returns(T::Hash[String, Integer]) }
      def issue_closures(repository, from:, to:)
        query = <<~GRAPHQL
          query($owner: String!, $name: String!, $since: DateTime!, $after: String) {
            repository(owner: $owner, name: $name) {
              issues(first: 100, after: $after, filterBy: {since: $since},
                     orderBy: {field: CREATED_AT, direction: ASC}) {
                nodes {
                  createdAt
                  author { login }
                  timelineItems(first: 100, itemTypes: [CLOSED_EVENT], since: $since) {
                    nodes {
                      ... on ClosedEvent {
                        actor { login }
                        createdAt
                        closer {
                          __typename
                          ... on Commit { associatedPullRequests(first: 1) { nodes { merged } } }
                        }
                      }
                    }
                    pageInfo { hasNextPage }
                  }
                }
                pageInfo { hasNextPage endCursor }
              }
            }
          }
        GRAPHQL
        owner, name = repository.split("/", 2)
        counts = T.let({}, T::Hash[String, Integer])
        GitHub::API.paginate_graphql(query, variables: { owner:, name:, since: "#{from}T00:00:00Z" }) do |result|
          issues = result.fetch("repository").fetch("issues")
          nodes = issues.fetch("nodes")
          relevant_issues = nodes.take_while { |issue| issue.fetch("createdAt") < "#{to}T00:00:00Z" }
          relevant_issues.each do |issue|
            timeline = issue.fetch("timelineItems")
            if timeline.fetch("pageInfo").fetch("hasNextPage")
              odie "Too many issue closures in #{repository}; use a shorter reporting period."
            end
            closers = timeline.fetch("nodes").filter_map do |event|
              date = event.fetch("createdAt")
              next if date < "#{from}T00:00:00Z" || date >= "#{to}T00:00:00Z"

              next if event.dig("closer", "__typename") == "PullRequest"
              next if event.dig("closer", "associatedPullRequests", "nodes")&.any? { |pr| pr.fetch("merged") }

              user = event.dig("actor", "login")
              next unless user.is_a?(String)
              next if user.casecmp?(issue.dig("author", "login").to_s)

              user.downcase
            end
            closers.uniq.each { |user| counts[user] = counts.fetch(user, 0) + 1 }
          end
          next({ "hasNextPage" => false }) if relevant_issues.length < nodes.length

          issues.fetch("pageInfo")
        end
        counts
      end

      sig { params(repository: String, number: Integer).returns(T::Hash[String, T.any(String, T::Array[String])]) }
      def pull_request_activity(repository, number)
        query = <<~GRAPHQL
          query($owner: String!, $name: String!, $number: Int!, $after: String) {
            repository(owner: $owner, name: $name) {
              pullRequest(number: $number) {
                mergedAt
                author { login }
                timelineItems(itemTypes: [PULL_REQUEST_REVIEW, REVIEW_DISMISSED_EVENT], first: 100, after: $after) {
                  nodes {
                    ...ReviewFields
                    ... on ReviewDismissedEvent {
                      createdAt
                      previousReviewState
                      review { ...ReviewFields }
                    }
                  }
                  pageInfo { hasNextPage endCursor }
                }
              }
            }
          }
          fragment ReviewFields on PullRequestReview {
            id
            author { login }
            submittedAt
            state
            authorCanPushToRepository
          }
        GRAPHQL
        owner, name = repository.split("/", 2)
        merged_at = T.let("", String)
        review_events = T.let([], T::Array[[String, String, String, String]])
        GitHub::API.paginate_graphql(query, variables: { owner:, name:, number: }) do |result|
          pull_request = result.fetch("repository").fetch("pullRequest")
          merged_at = pull_request["mergedAt"].to_s
          next({ "hasNextPage" => false }) if merged_at.empty?

          timeline = pull_request.fetch("timelineItems")
          timeline.fetch("nodes").each do |event|
            review = event["review"] || event
            reviewer = review.dig("author", "login")
            date = review["submittedAt"]
            next unless reviewer.is_a?(String)
            next unless date.is_a?(String)
            next if date > merged_at || reviewer.casecmp?(pull_request.dig("author", "login").to_s)
            next unless review.fetch("authorCanPushToRepository")

            state = event["previousReviewState"] || review.fetch("state")
            next unless ["APPROVED", "CHANGES_REQUESTED"].include?(state)

            review_events << [date, review.fetch("id"), reviewer.downcase, state]
            if event["previousReviewState"] && event.fetch("createdAt") <= merged_at
              review_events << [event.fetch("createdAt"), review.fetch("id"), reviewer.downcase, "DISMISSED"]
            end
          end
          timeline.fetch("pageInfo")
        end
        approvers = pull_request_approvers(repository, review_events)
        { "merged_at" => merged_at, "approvers" => approvers }
      end

      sig {
        params(repository: String, review_events: T::Array[[String, String, String, String]])
          .returns(T::Array[String])
      }
      def pull_request_approvers(repository, review_events)
        approvals = T.let({}, T::Hash[String, [String, String]])
        review_events.sort_by(&:first).each do |date, id, reviewer, state|
          if state == "APPROVED"
            approvals[id] = [reviewer, date]
          elsif repository == "Homebrew/brew"
            if state == "CHANGES_REQUESTED"
              approvals.reject! { |_, (author, _)| author == reviewer }
            elsif state == "DISMISSED"
              approvals.delete(id)
            end
          end
        end
        if repository == "Homebrew/brew"
          first_approval = approvals.values.min_by { |_, date| date }
          first_approval ? [first_approval.first] : []
        else
          approvals.values.map(&:first).uniq
        end
      end
    end
  end
end
