# typed: strict
# frozen_string_literal: true

module GitHub
  sig { params(user: String, repo: String, tag: String).returns(T::Hash[String, T.untyped]) }
  def self.get_release(user, repo, tag)
    url = "#{API_URL}/repos/#{user}/#{repo}/releases/tags/#{tag}"
    API.open_rest(url, request_method: :GET)
  end

  sig {
    params(user: String, repo: String, tag: String).returns(T.nilable(T::Hash[String, T.untyped]))
  }
  def self.get_draft_release(user, repo, tag)
    url = "#{API_URL}/repos/#{user}/#{repo}/releases"
    API.paginate_rest(url) do |releases|
      draft_release = releases.find { |release| release["draft"] && release["tag_name"] == tag }
      return draft_release if draft_release
    end
    nil
  end

  sig { params(user: String, repo: String).returns(T::Hash[String, T.untyped]) }
  def self.get_latest_release(user, repo)
    url = "#{API_URL}/repos/#{user}/#{repo}/releases/latest"
    API.open_rest(url, request_method: :GET)
  end

  sig { params(user: String, repo: String, tag: String, previous_tag: T.nilable(String)).returns(T::Hash[String, T.untyped]) }
  def self.generate_release_notes(user, repo, tag, previous_tag: nil)
    url = "#{API_URL}/repos/#{user}/#{repo}/releases/generate-notes"
    data = { tag_name: tag }
    data[:previous_tag_name] = previous_tag if previous_tag.present?
    API.open_rest(url, data:, request_method: :POST, scopes: CREATE_ISSUE_FORK_OR_PR_SCOPES)
  end

  sig {
    params(user: String, repo: String, tag: String, id: T.nilable(String), name: T.nilable(String),
           body: T.nilable(String), draft: T::Boolean).returns(T::Hash[String, T.untyped])
  }
  def self.create_or_update_release(user, repo, tag, id: nil, name: nil, body: nil, draft: false)
    url = "#{API_URL}/repos/#{user}/#{repo}/releases"
    method = if id
      url += "/#{id}"
      :PATCH
    else
      :POST
    end
    data = {
      tag_name: tag,
      name:     name || tag,
      draft:,
    }
    data[:body] = body if body.present?
    API.open_rest(url, data:, request_method: method, scopes: CREATE_ISSUE_FORK_OR_PR_SCOPES)
  end

  sig {
    params(user: String, repo: String, id: Integer, local_file: String, remote_file: T.nilable(String)).void
  }
  def self.upload_release_asset(user, repo, id, local_file:, remote_file: nil)
    url = "https://uploads.github.com/repos/#{user}/#{repo}/releases/#{id}/assets"
    url += "?name=#{remote_file}" if remote_file
    API.open_rest(url, data_binary_path: local_file, request_method: :POST, scopes: CREATE_ISSUE_FORK_OR_PR_SCOPES)
  end
end
