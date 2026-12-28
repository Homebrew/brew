# typed: strict
# frozen_string_literal: true

module GitHub
  sig { params(org: String, team: String).returns(T::Hash[String, String]) }
  def self.members_by_team(org, team)
    query = <<~EOS
        { organization(login: "#{org}") {
          teams(first: 100) {
            nodes {
              ... on Team { name }
            }
          }
          team(slug: "#{team}") {
            members(first: 100) {
              nodes {
                ... on User { login name }
              }
            }
          }
        }
      }
    EOS
    result = API.open_graphql(query, scopes: ["read:org", "user"])

    if result.dig("organization", "teams", "nodes").blank? || result.dig("organization", "team").blank?
      raise API::Error, "Could not access the team #{org}/#{team}. " \
                        "Please check that your GitHub account has access to the team and that your token has the " \
                        "required permissions."
    end

    result["organization"]["team"]["members"]["nodes"].to_h do |member|
      [member["login"], member["name"].presence || member["login"]]
    end
  end

  # Return published tiers with one-time prices expressed as monthly amounts.
  sig { params(user: String).returns(T::Array[{ description: String, monthly_amount: Integer }]) }
  def self.sponsorship_tiers(user)
    query = <<~EOS
      query($user: String!) {
        organization(login: $user) {
          sponsorsListing {
            tiers(first: 100, includeUnpublished: false) {
              nodes {
                description
                monthlyPriceInDollars
                isOneTime
              }
            }
          }
        }
      }
    EOS
    result = API.open_graphql(query, variables: { user: }, scopes: ["user"])
    Array(result.dig("organization", "sponsorsListing", "tiers", "nodes")).filter_map do |tier|
      next if tier.nil?

      months = tier["isOneTime"] ? 12 : 1
      { description: tier.fetch("description"), monthly_amount: tier.fetch("monthlyPriceInDollars") / months }
    end
  end

  sig {
    params(user: String)
      .returns(
        T::Array[{
          login:            String,
          monthly_amount:   Integer,
          name:             String,
          type:             String,
          tier_description: String,
          started_at:       String,
        }],
      )
  }
  def self.sponsorships(user)
    query = <<~EOS
        query($user: String!, $after: String) { organization(login: $user) {
          sponsorshipsAsMaintainer(first: 100, after: $after) {
            pageInfo {
              hasNextPage
              endCursor
            }
            nodes {
              isOneTimePayment
              tierSelectedAt
              createdAt
              tier {
                monthlyPriceInDollars
                description
              }
              sponsorEntity {
                __typename
                ... on Organization { login name }
                ... on User { login name }
              }
            }
          }
        }
      }
    EOS

    sponsorships = T.let([], T::Array[T::Hash[String, T.untyped]])
    errors = T.let([], T::Array[T::Hash[String, T.untyped]])

    API.paginate_graphql(query, variables: { user: }, scopes: ["user"], raise_errors: false) do |result|
      # Some organisations do not permit themselves to be queried through the
      # API like this and raise an error so handle these errors later.
      # This has been reported to GitHub.
      errors += result["errors"] if result["errors"].present?

      current_sponsorships = result.dig("data", "organization", "sponsorshipsAsMaintainer")
      # if `current_sponsorships` is blank, then there should be errors to report.
      next { "hasNextPage" => false } if current_sponsorships.blank?

      # The organisations mentioned above will show up as nil nodes.
      if (nodes = current_sponsorships["nodes"].compact.presence)
        sponsorships += nodes
      end

      current_sponsorships.fetch("pageInfo")
    end

    # Only raise errors if we didn't get any sponsorships.
    raise API::Error, errors.map { |e| e["message"] }.join("\n") if sponsorships.blank? && errors.present?

    sponsorships.filter_map do |sponsorship|
      next if sponsorship["isOneTimePayment"]

      sponsor = sponsorship["sponsorEntity"]
      tier = sponsorship["tier"].presence || {}

      {
        name:             sponsor["name"].presence || sponsor["login"],
        login:            sponsor["login"],
        type:             sponsor["__typename"],
        monthly_amount:   tier.fetch("monthlyPriceInDollars", 0),
        tier_description: tier.fetch("description", ""),
        started_at:       (sponsorship["tierSelectedAt"] || sponsorship["createdAt"]).to_s,
      }
    end
  end

  sig { params(organisation: String, from: String, to: String, verbose: T::Boolean).returns(T::Array[String]) }
  def self.organisation_repositories(organisation, from, to, verbose)
    from_date = Date.parse(from)
    to_date = Date.parse(to)

    rest_api_url = "#{GitHub::API_URL}/orgs/#{organisation}/repos"
    params = "type=sources"
    repositories = []
    GitHub::API.paginate_rest(rest_api_url, per_page: MAX_PER_PAGE, additional_query_params: params) do |result|
      repositories.concat(result)
    end
    repositories.filter_map do |repository|
      pushed_at = Date.parse(repository.fetch("pushed_at"))
      created_at = Date.parse(repository.fetch("created_at"))
      archived_at = Date.parse(repository.fetch("archived_at", from))
      full_name = repository.fetch("full_name")

      not_pushed = pushed_at < from_date
      not_created = created_at > to_date
      archived = archived_at < from_date

      if not_pushed || not_created || archived
        if verbose
          reasons = []
          reasons << "not pushed" if not_pushed
          reasons << "not created" if not_created
          reasons << "archived" if archived
          opoo "Repository #{full_name} #{reasons.join(", ")} from #{from_date} to #{to_date}. Skipping."
        end

        next
      end

      full_name
    end
  end
end
