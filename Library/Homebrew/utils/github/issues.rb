# typed: strict
# frozen_string_literal: true

module GitHub
  sig { params(repo: String, state: String, labels: String).returns(T::Array[T::Hash[String, T.untyped]]) }
  def self.issues(repo:, state:, labels:)
    uri = url_to("repos", repo, "issues")
    uri.query = URI.encode_www_form(state:, labels:)
    API.open_rest(uri)
  end

  sig { params(query: String, qualifiers: T.anything).returns(T::Array[T::Hash[String, T.untyped]]) }
  def self.search_issues(query, **qualifiers)
    json = search("issues", query, **qualifiers)
    json.fetch("items", [])
  end

  sig { params(files: T::Hash[String, { content: String }], description: String, private: T::Boolean).returns(String) }
  def self.create_gist(files, description, private:)
    url = "#{API_URL}/gists"
    data = { "public" => !private, "files" => files, "description" => description }
    API.open_rest(url, data:, scopes: CREATE_GIST_SCOPES)["html_url"]
  end

  sig { params(repo: String, title: String, body: String).returns(String) }
  def self.create_issue(repo, title, body)
    url = "#{API_URL}/repos/#{repo}/issues"
    data = { "title" => title, "body" => body }
    API.open_rest(url, data:, scopes: CREATE_ISSUE_FORK_OR_PR_SCOPES)["html_url"]
  end

  sig { params(repo: String, issue: T.any(String, Integer), body: String).returns(T::Hash[String, T.untyped]) }
  def self.create_issue_comment(repo, issue, body)
    url = "#{API_URL}/repos/#{repo}/issues/#{issue}/comments"
    API.open_rest(url, data: { body: }, scopes: CREATE_ISSUE_FORK_OR_PR_SCOPES)
  end

  sig {
    params(
      name:            String,
      tap:             T.nilable(Tap),
      tap_remote_repo: T.nilable(String),
      state:           T.nilable(String),
      type:            T.nilable(String),
    ).returns(T::Array[T::Hash[String, T.untyped]])
  }
  def self.issues_for_formula(name, tap: CoreTap.instance, tap_remote_repo: tap&.full_name, state: nil, type: nil)
    return [] unless tap_remote_repo

    search_issues(name, repo: tap_remote_repo, state:, type:, in: "title")
  end

  sig { params(query: String, only: T.nilable(T.any(Symbol, String))).void }
  def self.print_pull_requests_matching(query, only = nil)
    open_or_closed_prs = search_issues(query, is: only, type: "pr", user: "Homebrew")

    open_prs, closed_prs = open_or_closed_prs.partition { |pr| pr["state"] == "open" }
                                             .map { |prs| prs.map { |pr| "#{pr["title"]} (#{pr["html_url"]})" } }

    if open_prs.present?
      ohai "Open pull requests"
      open_prs.each { |pr| puts pr }
    end

    if closed_prs.present?
      puts if open_prs.present?

      ohai "Closed pull requests"
      closed_prs.take(20).each { |pr| puts pr }

      puts "..." if closed_prs.count > 20
    end

    puts "No pull requests found for #{query.inspect}" if open_prs.blank? && closed_prs.blank?
  end

  sig { params(main_params: String, qualifiers: T.anything).returns(String) }
  def self.search_query_string(*main_params, **qualifiers)
    params = T.let(main_params.to_a, T::Array[T.nilable(String)])

    from = qualifiers.fetch(:from, nil)
    to = qualifiers.fetch(:to, nil)

    params << if from && to
      "created:#{from}..#{to}"
    elsif from
      "created:>=#{from}"
    elsif to
      "created:<=#{to}"
    end

    params += qualifiers.except(:args, :from, :to).flat_map do |key, value|
      qualifier = key.to_s.tr("_", "-")
      Array(value).map { |v| "#{qualifier}:#{v}" }
    end

    search_terms = URI.encode_www_form_component(params.compact.join(" "))
    "q=#{search_terms}&per_page=#{MAX_PER_PAGE}"
  end

  sig { params(entity: String, queries: String, qualifiers: T.anything).returns(T::Hash[String, T.untyped]) }
  def self.search(entity, *queries, **qualifiers)
    uri = url_to "search", entity
    uri.query = search_query_string(*queries, **qualifiers)
    API.open_rest(uri)
  end
end
