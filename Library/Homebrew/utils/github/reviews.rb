# typed: strict
# frozen_string_literal: true

module GitHub
  sig {
    params(user: String, repo: String, pull_request: T.any(String, Integer), commit: T.nilable(String))
      .returns(T::Array[T::Hash[String, T.untyped]])
  }
  def self.repository_approved_reviews(user, repo, pull_request, commit: nil)
    query = <<~EOS
      { repository(name: "#{repo}", owner: "#{user}") {
          pullRequest(number: #{pull_request}) {
            reviews(states: APPROVED, first: 100) {
              nodes {
                author {
                  ... on User { databaseId }
                  ... on Organization { databaseId }
                }
                authorAssociation
                commit { oid }
              }
            }
          }
        }
      }
    EOS

    result = API.open_graphql(query)
    reviews = result["repository"]["pullRequest"]["reviews"]["nodes"]

    valid_associations = %w[MEMBER OWNER]
    profiles = {}
    reviews.filter_map do |r|
      next if commit.present? && commit != r["commit"]["oid"]
      next unless valid_associations.include? r["authorAssociation"]

      id = r.dig("author", "databaseId")
      next unless id

      # The public profile exposes the email without a GraphQL user:email scope.
      author = profiles[id] ||= API.open_rest(url_to("user", id))
      login = author.fetch("login")

      {
        "email" => author["email"].presence || "#{id}+#{login}@users.noreply.github.com",
        "name"  => author["name"].presence || login,
        "login" => login,
      }
    end
  end

  MAXIMUM_OPEN_PRS = 15

  sig { params(tap: T.nilable(Tap)).returns(T::Boolean) }
  def self.too_many_open_prs?(tap)
    # We don't enforce unofficial taps.
    return false if tap.nil? || !tap.official?

    # BrewTestBot can open as many PRs as it wants.
    return false if ENV["HOMEBREW_TEST_BOT_AUTOBUMP"].present?

    odie "Cannot count PRs as `$HOMEBREW_NO_GITHUB_API` is set!" if Homebrew::EnvConfig.no_github_api?

    query = <<~EOS
      query($after: String) {
        viewer {
          login
          pullRequests(first: 100, states: OPEN, after: $after) {
            totalCount
            nodes {
              baseRepository {
                owner {
                  login
                }
              }
            }
            pageInfo {
              hasNextPage
              endCursor
            }
          }
        }
      }
    EOS
    puts

    homebrew_prs_count = 0

    begin
      API.paginate_graphql(query) do |result|
        data = result.fetch("viewer")
        github_user = data.fetch("login")

        # BrewTestBot can open as many PRs as it wants.
        return false if github_user.casecmp?("brewtestbot")

        pull_requests = data.fetch("pullRequests")
        return false if pull_requests.fetch("totalCount") < MAXIMUM_OPEN_PRS

        homebrew_prs_count += pull_requests.fetch("nodes").count do |node|
          node.dig("baseRepository", "owner", "login").casecmp?("homebrew")
        end
        return true if homebrew_prs_count >= MAXIMUM_OPEN_PRS

        pull_requests.fetch("pageInfo")
      end
    rescue => e
      # Ignore SAML access errors (https://github.com/Homebrew/brew/issues/18610) and related
      # IP allow list errors (https://github.com/orgs/Homebrew/discussions/6263)
      return false if e.message.include?("Resource protected by organization SAML enforcement") ||
                      e.message.include?("your IP address is not permitted to access this resource")

      raise
    end

    false
  end

  sig {
    params(user: String, reviewed_by: String, from: T.nilable(String), to: T.nilable(String))
      .returns(T::Array[T::Hash[String, T.untyped]])
  }
  def self.search_approved_pull_requests_in_user_or_organisation(user, reviewed_by, from:, to:)
    search_issues("", is: "pr", review: "approved", user:, reviewed_by:, from:, to:)
  rescue GitHub::API::ValidationFailedError
    opoo "Couldn't search GitHub for PRs reviewed by #{reviewed_by}. Their profile might be private. Defaulting to 0."
    []
  end
end
