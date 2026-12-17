# typed: strict
# frozen_string_literal: true

module SharedAudits
  SELF_SUBMISSION_THRESHOLD_MULTIPLIER = 3

  @pull_request_author = T.let(nil, T.nilable(String))
  @pull_request_author_computed = T.let(false, T::Boolean)
  @self_submission_cache = T.let({}, T::Hash[String, T::Boolean])
  @pull_request_commit_email_domains = T.let(nil, T.nilable(T::Array[String]))

  sig { returns(T.nilable(String)) }
  def self.pull_request_author
    return @pull_request_author if @pull_request_author_computed

    @pull_request_author_computed = true
    @pull_request_author = github_event_pull_request_value("user", "login")
  end

  sig { returns(T::Array[String]) }
  def self.pull_request_commit_email_domains
    @pull_request_commit_email_domains ||= begin
      commits_url = github_event_pull_request_value("commits_url")
      commits = []
      if commits_url.present?
        GitHub::API.paginate_rest(commits_url) do |page_commits, _page|
          commits.concat(page_commits)
        end
      end
      commits.filter_map { |commit| commit.dig("commit", "author", "email").to_s.split("@").last&.downcase }
    rescue GitHub::API::Error
      []
    end
  end

  sig { params(urls: T::Hash[Symbol, T.nilable(String)]).returns(T.nilable([Symbol, String])) }
  def self.commit_email_domain_match(urls)
    urls.each do |stanza, url|
      next unless url

      domain = url_domain(url)
      next if domain.nil? || git_forge_domain?(domain)
      next if pull_request_commit_email_domains.none? { |email_domain| domain_or_subdomain?(domain, email_domain) }

      return [stanza, domain]
    end
    nil
  end

  sig { params(urls: T::Hash[Symbol, T.nilable(String)]).returns(T.nilable(String)) }
  def self.self_submission_problem(urls)
    return if urls.values.compact.grep(Regexp.union(NOTABILITY_REPOSITORY_REGEXES.values)).any?

    match = commit_email_domain_match(urls)
    return if match.nil?

    stanza, domain = match
    "Self-submitted (a commit author's email address matches the `#{stanza}` domain `#{domain}`) " \
      "without a GitHub, GitLab, Bitbucket or Codeberg repository to assess its notability. " \
      "This is not an automatic rejection, but the pull request author must provide evidence that it is notable."
  end

  sig { params(submitter: T.nilable(String), repo_owner: String).returns(T::Boolean) }
  def self.self_submission?(submitter, repo_owner)
    return false if submitter.blank?
    return false if repo_owner.empty?

    submitter.casecmp?(repo_owner)
  end

  sig { params(repo_owner: String).returns(T::Boolean) }
  def self.self_submission_for_repo_owner?(repo_owner)
    return false if repo_owner.blank?

    submitter = pull_request_author
    return false if submitter.blank?

    key = repo_owner.downcase
    return @self_submission_cache.fetch(key) if @self_submission_cache.key?(key)

    @self_submission_cache[key] = self_submission?(submitter, repo_owner)
  end

  sig { params(thresholds: T::Hash[Symbol, Integer], self_submission: T::Boolean).returns(T::Hash[Symbol, Integer]) }
  def self.notability_thresholds_for(thresholds, self_submission)
    return thresholds unless self_submission

    thresholds.transform_values { |value| value * SELF_SUBMISSION_THRESHOLD_MULTIPLIER }
  end

  sig { params(keys: String).returns(T.nilable(String)) }
  private_class_method def self.github_event_pull_request_value(*keys)
    github_event_path = ENV.fetch("GITHUB_EVENT_PATH", nil)
    return if github_event_path.blank?

    JSON.parse(File.read(github_event_path)).dig("pull_request", *keys)
  rescue Errno::ENOENT, JSON::ParserError
    nil
  end
end
