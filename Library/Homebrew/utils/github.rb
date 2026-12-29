# typed: strict
# frozen_string_literal: true

require "uri"
require "utils/github/actions"
require "utils/github/workflows"
require "utils/github/api"
require "utils/output"

require "system_command"
require "utils/github/commits"
require "utils/github/issues"
require "utils/github/organisation"
require "utils/github/pull_requests"
require "utils/github/releases"
require "utils/github/reviews"

# A module that interfaces with GitHub, code like PAT scopes, credential handling and API errors.
#
# @api internal
module GitHub
  extend Workflows
  extend SystemCommand::Mixin
  extend Utils::Output::Mixin

  MAX_PER_PAGE = 100

  WorkflowArray = T.type_alias { [T::Array[T::Hash[String, T.untyped]], String, String, String, String, T::Array[String], String] }

  sig { params(user: String, repo: String).returns(T::Hash[String, T.untyped]) }
  def self.repository(user, repo)
    API.open_rest(url_to("repos", user, repo))
  end

  sig { returns(T::Hash[String, T.untyped]) }
  def self.user
    @user ||= T.let(API.open_rest("#{API_URL}/user"), T.nilable(T::Hash[String, T.untyped]))
  end

  sig { params(repo: String, org: T.nilable(String)).returns(T::Hash[String, T.untyped]) }
  def self.create_fork(repo, org: nil)
    url = "#{API_URL}/repos/#{repo}/forks"
    data = {}
    data[:organization] = org if org
    scopes = CREATE_ISSUE_FORK_OR_PR_SCOPES
    API.open_rest(url, data:, scopes:)
  end

  sig { params(repo: String, org: T.nilable(String)).returns(T::Boolean) }
  def self.fork_exists?(repo, org: nil)
    reponame = repo.split("/").fetch(1)

    username = org || API.open_rest(url_to("user")) { |json| json["login"] }
    json = API.open_rest(url_to("repos", username, reponame))

    return false if json["message"] == "Not Found"

    true
  rescue API::HTTPNotFoundError
    false
  end

  sig { params(repo: String, title: String, head: String, base: String, body: String).returns(T::Hash[String, T.untyped]) }
  def self.create_pull_request(repo, title, head, base, body)
    url = "#{API_URL}/repos/#{repo}/pulls"
    data = { title:, head:, base:, body:, maintainer_can_modify: true }
    scopes = CREATE_ISSUE_FORK_OR_PR_SCOPES
    API.open_rest(url, data:, scopes:)
  end

  # We default to private if we aren't sure or if the GitHub API is disabled.
  sig { params(full_name: String).returns(T::Boolean) }
  def self.private_repo?(full_name)
    uri = url_to "repos", full_name
    API.open_rest(uri) { |json| json.fetch("private", true) }
  end

  sig { params(subroutes: T.any(String, Integer)).returns(URI::Generic) }
  def self.url_to(*subroutes)
    URI.parse([API_URL, *subroutes].join("/"))
  end

  sig { params(user: String, repo: String, workflow: String, ref: String, inputs: T.anything).void }
  def self.workflow_dispatch_event(user, repo, workflow, ref, **inputs)
    url = "#{API_URL}/repos/#{user}/#{repo}/actions/workflows/#{workflow}/dispatches"
    API.open_rest(url, data:           { ref:, inputs: },
                       request_method: :POST,
                       scopes:         CREATE_ISSUE_FORK_OR_PR_SCOPES)
  end

  sig { params(user: String, repo: String, ref: T.nilable(String)).returns(T.nilable(String)) }
  def self.get_repo_license(user, repo, ref: nil)
    url = "#{API_URL}/repos/#{user}/#{repo}/license"
    url += "?ref=#{ref}" if ref.present?
    response = API.open_rest(url)
    return unless response.key?("license")

    response["license"]["spdx_id"]
  rescue API::HTTPNotFoundError
    nil
  rescue API::AuthenticationFailedError => e
    raise unless e.message.match?(API::GITHUB_IP_ALLOWLIST_ERROR)
  end
end
