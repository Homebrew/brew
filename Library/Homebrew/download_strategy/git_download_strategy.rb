# typed: strict
# frozen_string_literal: true

require "timeout"
require "utils/timer"

# Strategy for downloading a Git repository.
#
# @api public
class GitDownloadStrategy < VCSDownloadStrategy
  MINIMUM_COMMIT_HASH_LENGTH = 7
  NO_RECURSE_SUBMODULES = "--no-recurse-submodules"
  private_constant :NO_RECURSE_SUBMODULES

  # Formula `url` specs reach download strategies as arbitrary options.
  sig {
    params(
      url:       String,
      name:      String,
      version:   T.nilable(T.any(String, Version)),
      tag:       T.nilable(String),
      branch:    T.nilable(String),
      revisions: T.nilable(T::Hash[T.any(Symbol, String), String]),
      revision:  T.nilable(String),
      only_path: T.nilable(String),
      meta:      T.anything,
    ).void
  }
  def initialize(url, name, version, tag: nil, branch: nil, revisions: nil, revision: nil, only_path: nil, **meta)
    # Needs to be before the call to `super`, as the VCSDownloadStrategy's
    # constructor calls `cache_tag` and sets the cache path.
    only_path = only_path.presence
    if only_path
      # "Cone" mode of sparse checkout requires patterns to be directories
      only_path = "/#{only_path}" unless only_path.start_with?("/")
      only_path = "#{only_path}/" unless only_path.end_with?("/")
    end
    @only_path = only_path

    super
    @ref_type ||= T.let(:branch, T.nilable(Symbol))
    @ref ||= T.let("master", T.untyped)
  end

  sig { override.params(timeout: T.nilable(T.any(Float, Integer))).void }
  def fetch(timeout: nil)
    require "utils/git"
    Utils::Git.ensure_installed!
    super
  end

  # Returns the most recent modified time for all files in the current working directory after stage.
  #
  # @api public
  sig { override.returns(Time) }
  def source_modified_time
    result = system_command("git", args: ["--git-dir", git_dir, "show", "-s", "--format=%cD"],
                                   env:  local_git_env, print_stderr: false)
    raise "Failed to read the Git commit time:\n#{result.stderr}" unless result.success?

    Time.parse(result.stdout)
  end

  sig { override.returns(T.nilable(String)) }
  def source_revision = current_revision.presence

  # Return last commit's unique identifier for the repository if fetched locally.
  #
  # @api public
  sig { override.returns(String) }
  def last_commit
    args = ["--git-dir", git_dir, "rev-parse", "--short=#{MINIMUM_COMMIT_HASH_LENGTH}", "HEAD"]
    @last_commit ||= system_command("git", args:, env: local_git_env, print_stderr: false).stdout.chomp.presence
    @last_commit || ""
  end

  sig { returns(T::Boolean) }
  def ref?
    # Git before 2.45 ignores GIT_NO_LAZY_FETCH, so deny transports during the cache check too.
    system_command(
      "git",
      args:         ["--git-dir", git_dir, "rev-parse", "-q", "--verify", "--end-of-options", "#{@ref}^{commit}"],
      env:          env.merge("GIT_NO_LAZY_FETCH" => "1", "GIT_ALLOW_PROTOCOL" => ""),
      print_stderr: false,
    ).success?
  end

  private

  sig { override.returns(String) }
  def cache_tag
    if partial_clone_sparse_checkout?
      "git-sparse"
    else
      "git"
    end
  end

  sig { override.params(timeout: T.nilable(Time)).void }
  def update(timeout: nil)
    config_repo
    update_repo(timeout:)
    checkout(timeout:)
    reset
    update_submodules(timeout:) if submodules?
  end

  sig { returns(T::Boolean) }
  def shallow_dir?
    (git_dir/"shallow").exist?
  end

  sig { returns(Pathname) }
  def git_dir
    cached_location/".git"
  end

  sig { override.returns(String) }
  def current_revision
    system_command("git", args: ["--git-dir", git_dir, "rev-parse", "-q", "--verify", "HEAD"],
                          env: local_git_env, print_stderr: false).stdout.strip
  end

  sig { override.returns(T::Boolean) }
  def repo_valid?
    silent_command("git", args: ["-C", cached_location, "status", "-s"]).success?
  end

  sig { returns(T::Boolean) }
  def submodules?
    (cached_location/".gitmodules").exist?
  end

  sig { returns(T::Boolean) }
  def partial_clone_sparse_checkout?
    return false if @only_path.blank?

    require "utils/git"
    Utils::Git.supports_partial_clone_sparse_checkout?
  end
end

require_relative "git_download_strategy/environment"
require_relative "git_download_strategy/checkout"
