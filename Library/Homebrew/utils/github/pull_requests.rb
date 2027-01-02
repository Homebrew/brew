# typed: strict
# frozen_string_literal: true

module GitHub
  sig { params(name: String, version: T.nilable(String)).returns(Regexp) }
  def self.pull_request_title_regex(name, version = nil)
    return /(?:^|\s)#{Regexp.quote(name)}(?::|,|\s|$)/i if version.blank?

    /(?:^|\s)#{Regexp.quote(name)}(?::|,|\s)(?:.*\s)?#{Regexp.quote(version)}(?::|,|\s|$)/i
  end

  sig {
    params(name: String, tap_remote_repo: String, state: T.nilable(String), version: T.nilable(String))
      .returns(T::Array[T::Hash[String, T.untyped]])
  }
  def self.fetch_pull_requests(name, tap_remote_repo, state: nil, version: nil)
    return [] if Homebrew::EnvConfig.no_github_api?

    regex = pull_request_title_regex(name, version)
    query = "is:pr #{name} #{version}".strip

    # Unauthenticated users cannot use GraphQL so use search REST API instead.
    # Limit for this is 30/minute so is usually OK unless you're spamming bump PRs (e.g. CI).
    if API.credentials_type == :none
      return issues_for_formula(query, tap_remote_repo:, state:).select do |pr|
        pr["html_url"].include?("/pull/") && regex.match?(pr["title"])
      end
    elsif state == "open" && ENV["GITHUB_REPOSITORY_OWNER"] == "Homebrew"
      # Try use PR API, which might be cheaper on rate limits in some cases.
      # The rate limit of the search API under GraphQL is unclear as it
      # costs the same as any other query according to /rate_limit.
      # The PR API is also not very scalable so limit to Homebrew CI.
      return fetch_open_pull_requests(name, tap_remote_repo, version:)
    end

    query += " repo:#{tap_remote_repo} in:title"
    query += " state:#{state}" if state.present?
    graphql_query = <<~EOS
      query($query: String!, $after: String) {
        search(query: $query, type: ISSUE, first: 100, after: $after) {
          nodes {
            ... on PullRequest {
              number
              title
              url
              state
            }
          }
          pageInfo {
            hasNextPage
            endCursor
          }
        }
      }
    EOS
    variables = { query: }

    pull_requests = []
    API.paginate_graphql(graphql_query, variables:) do |result|
      data = result["search"]
      pull_requests.concat(data["nodes"].select { |pr| regex.match?(pr["title"]) }.map do |pr|
        pr.merge({
          "html_url" => pr.delete("url"),
          "state"    => pr.fetch("state").downcase,
        })
      end)
      data["pageInfo"]
    end
    pull_requests
  rescue API::RateLimitExceededError => e
    opoo e.message
    pull_requests || []
  end

  sig {
    params(name: String, tap_remote_repo: String, version: T.nilable(String))
      .returns(T::Array[T::Hash[String, T.any(Integer, String)]])
  }
  def self.fetch_open_pull_requests(name, tap_remote_repo, version: nil)
    return [] if tap_remote_repo.blank?

    # Bust the cache every three minutes.
    cache_expiry = 3 * 60
    cache_epoch = Time.now - (Time.now.to_i % cache_expiry)
    cache_key = "#{tap_remote_repo}_#{cache_epoch.to_i}"

    @open_pull_requests ||= T.let({}, T.nilable(T::Hash[String, T.untyped]))
    pull_requests = @open_pull_requests[cache_key]
    if pull_requests.nil?
      query = <<~EOS
        query($owner: String!, $repo: String!, $states: [PullRequestState!], $after: String) {
          repository(owner: $owner, name: $repo) {
            pullRequests(states: $states, first: 100, after: $after) {
              nodes {
                number
                title
                url
              }
              pageInfo {
                hasNextPage
                endCursor
              }
            }
          }
        }
      EOS
      owner, repo = tap_remote_repo.split("/")
      variables = { owner:, repo:, states: ["OPEN"] }

      pull_requests = []
      begin
        API.paginate_graphql(query, variables:) do |result|
          data = result.dig("repository", "pullRequests")
          pull_requests.concat(data["nodes"])
          data["pageInfo"]
        end
        @open_pull_requests[cache_key] = pull_requests
      rescue API::RateLimitExceededError => e
        # Use the pages fetched so far but do not cache them so the next lookup retries.
        opoo e.message
      end
    end

    regex = pull_request_title_regex(name, version)
    pull_requests.select { |pr| regex.match?(pr["title"]) }
                 .map { |pr| pr.except("url").merge("html_url" => pr["url"]) }
  end

  # Check for duplicate pull requests that modify the same file.
  #
  # Exits the process on duplicates if `strict` or both `version` and
  # `official_tap`, otherwise warns.
  #
  # @api internal
  sig {
    params(
      name:            String,
      tap_remote_repo: String,
      file:            String,
      quiet:           T::Boolean,
      state:           T.nilable(String),
      version:         T.nilable(String),
      official_tap:    T::Boolean,
      strict:          T::Boolean,
    ).void
  }
  def self.check_for_duplicate_pull_requests(name, tap_remote_repo, file:, quiet: false, state: nil,
                                             version: nil, official_tap: true, strict: false)
    pull_requests = fetch_pull_requests(name, tap_remote_repo, state:, version:)

    pull_requests.select! do |pr|
      get_pull_request_changed_files(
        tap_remote_repo, pr["number"]
      ).any? { |f| f["filename"] == file }
    end
    return if pull_requests.blank?

    confidence = version ? "are" : "might be"
    state_prefix = state ? "#{state} " : ""
    pr_list = pull_requests.map { |pr| "#{pr["title"]} #{pr["html_url"]}" }.join("\n")
    duplicates_message = <<~EOS
      These #{state_prefix}pull requests #{confidence} duplicates:
      #{pr_list}
    EOS
    error_message = <<~EOS
      Only open a pull request manually if you're sure it isn't a duplicate.
      Explain why in the pull request description.
    EOS

    if strict || (version && official_tap)
      odie <<~EOS
        #{duplicates_message.chomp}
        #{error_message}
      EOS
    elsif !official_tap
      opoo duplicates_message
    elsif quiet
      opoo <<~EOS
        Found a possible duplicate pull request for #{name}.
        #{error_message.chomp}
      EOS
    else
      opoo <<~EOS
        #{duplicates_message.chomp}
        #{error_message}
      EOS
    end
  end
end
