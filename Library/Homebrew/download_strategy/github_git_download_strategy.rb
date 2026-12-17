# typed: strict
# frozen_string_literal: true

# Strategy for downloading a Git repository from GitHub.
#
# @api public
class GitHubGitDownloadStrategy < GitDownloadStrategy
  sig { returns(T.nilable(String)) }
  attr_reader :user

  sig { returns(T.nilable(String)) }
  attr_reader :repo

  # Formula `url` specs reach download strategies as arbitrary options.
  sig {
    params(
      url:       String,
      name:      String,
      version:   T.nilable(Version),
      tag:       T.nilable(String),
      branch:    T.nilable(String),
      revisions: T.nilable(T::Hash[T.any(Symbol, String), String]),
      revision:  T.nilable(String),
      only_path: T.nilable(String),
      meta:      T.anything,
    ).void
  }
  def initialize(url, name, version, tag: nil, branch: nil, revisions: nil, revision: nil, only_path: nil, **meta)
    super
    @version = version
    @github_last_commit = T.let(nil, T.nilable(String))

    match_data = %r{^https?://github\.com/(?<user>[^/]+)/(?<repo>[^/]+)\.git$}.match(@url)
    return unless match_data

    @user = T.let(match_data[:user], T.nilable(String))
    @repo = T.let(match_data[:repo], T.nilable(String))
  end

  sig { override.returns(String) }
  def latest_commit
    github_last_commit || super
  end

  sig { override.params(commit: T.nilable(String)).returns(T::Boolean) }
  def commit_outdated?(commit)
    # Fall back to fetching the repository if the GitHub API cannot tell us the latest commit.
    last_commit = github_last_commit
    return super if last_commit.blank?
    return true unless commit
    return true unless last_commit.start_with?(commit)

    user, repo = github_user_and_repo
    if GitHub.multiple_short_commits_exist?(user, repo, commit)
      true
    else
      head_version.update_commit(commit)
      false
    end
  end

  sig { returns(String) }
  def default_refspec
    if default_branch
      "+refs/heads/#{default_branch}:refs/remotes/origin/#{default_branch}"
    else
      super
    end
  end

  sig { returns(T.nilable(String)) }
  def default_branch
    return @default_branch if defined?(@default_branch)

    git_download_command! args: ["remote", "set-head", "origin", "--auto"]

    result = command! "git",
                      args:  ["symbolic-ref", "refs/remotes/origin/HEAD"],
                      chdir: cached_location

    branch = result.stdout[%r{^refs/remotes/origin/(.*)$}, 1]
    @default_branch = T.let(branch, T.nilable(String))
  end

  private

  sig { returns(T.nilable(String)) }
  def github_last_commit
    user, repo = github_user_and_repo
    @github_last_commit ||= GitHub.last_commit(user, repo, @ref, head_version, length: MINIMUM_COMMIT_HASH_LENGTH)
  end

  sig { returns([String, String]) }
  def github_user_and_repo
    user = @user
    repo = @repo
    raise ArgumentError, "#{url} is not a GitHub repository URL" if user.nil? || repo.nil?

    [user, repo]
  end

  sig { returns(Version) }
  def head_version
    version = self.version
    raise ArgumentError, "#{url} has no version" unless version.is_a?(Version)

    version
  end
end
