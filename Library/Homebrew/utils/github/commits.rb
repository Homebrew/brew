# typed: strict
# frozen_string_literal: true

module GitHub
  sig { params(tap_remote_repo: String, pull_request: T.any(String, Integer)).returns(T::Array[T.untyped]) }
  def self.get_pull_request_changed_files(tap_remote_repo, pull_request)
    files = []
    API.paginate_rest(url_to("repos", tap_remote_repo, "pulls", pull_request, "files")) do |result|
      files.concat(result)
    end
    files
  end

  sig {
    params(user: String, repo: String, pull_request: T.any(String, Integer), per_page: Integer)
      .returns(T::Array[String])
  }
  def self.pull_request_commits(user, repo, pull_request, per_page: MAX_PER_PAGE)
    pr_data = API.open_rest(url_to("repos", user, repo, "pulls", pull_request))
    commits_api = pr_data["commits_url"]
    commit_count = pr_data["commits"]
    commits = []

    if commit_count > API_MAX_ITEMS
      raise API::Error, "Getting #{commit_count} commits would exceed limit of #{API_MAX_ITEMS} API items!"
    end

    API.paginate_rest(commits_api, per_page:) do |result, page|
      commits.concat(result.map { |c| c["sha"] })
      break if commits.length >= commit_count || page * per_page >= commit_count
    end

    if commits.length != commit_count
      raise API::Error, "Expected #{commit_count} commits but actually got #{commits.length}!"
    end

    commits
  end

  sig { params(user: String, repo: String, pull_request: T.any(String, Integer)).returns(T::Array[String]) }
  def self.pull_request_labels(user, repo, pull_request)
    pr_data = API.open_rest(url_to("repos", user, repo, "pulls", pull_request))
    pr_data["labels"].map { |label| label["name"] }
  end

  sig {
    params(user: String, repo: String, ref: String, version: Version,
           length: T.nilable(Integer)).returns(T.nilable(String))
  }
  def self.last_commit(user, repo, ref, version, length: nil)
    return if Homebrew::EnvConfig.no_github_api?

    require "utils/curl"
    result = Utils::Curl.curl_output(
      "--silent", "--head", "--location",
      "--header", "Accept: application/vnd.github.sha",
      *API.credentials_curl_args,
      url_to("repos", user, repo, "commits", ref).to_s,
      secrets: [API.credentials].compact
    )

    return unless result.status.success?

    commit = result.stdout[/^ETag: "(\h+)"/i, 1]
    return if commit.blank?

    if length
      return if commit.length < length

      commit = commit[0, length]
      odie "commit does not exist" unless commit

      # We return nil if the following fails as we currently don't have a way to
      # determine the reason for the failure. This means we can't distinguish a
      # GitHub API rate limit from a non-unique short commit where the latter
      # needs (n+1) or more characters to match `git rev-parse --short=n`.
      return if multiple_short_commits_exist?(user, repo, commit)
    end

    version.update_commit(commit)
    commit
  end

  sig { params(user: String, repo: String, commit: String).returns(T::Boolean) }
  def self.multiple_short_commits_exist?(user, repo, commit)
    return false if Homebrew::EnvConfig.no_github_api?

    require "utils/curl"
    result = Utils::Curl.curl_output(
      "--silent", "--head", "--location",
      "--header", "Accept: application/vnd.github.sha",
      *API.credentials_curl_args,
      "--output", File::NULL,
      *Utils::Curl.curl_http_code_write_out_args,
      url_to("repos", user, repo, "commits", commit).to_s,
      secrets: [API.credentials].compact
    )

    return true unless result.status.success?
    return true if (output = result.stdout).blank?

    output != "200"
  end
end
