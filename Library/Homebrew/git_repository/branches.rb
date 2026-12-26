# typed: strict
# frozen_string_literal: true

class GitRepository
  # Gets the name of the currently checked-out branch, or HEAD if the repository is in a detached HEAD state.
  sig { params(safe: T::Boolean).returns(T.nilable(String)) }
  def branch_name(safe: false)
    ref = popen_git("rev-parse", "--symbolic-full-name", "HEAD", safe:)
    return if ref.blank?
    return "HEAD" if ref == "HEAD"

    refs_format = "refs/heads/"
    return ref.delete_prefix(refs_format) if ref.start_with?(refs_format)

    raise "Unexpected HEAD ref format: #{ref}"
  end

  # Change the name of a local branch
  sig { params(old: String, new: String).void }
  def rename_branch(old:, new:)
    popen_git("branch", "-m", old, new)
  end

  # Set an upstream branch for a local branch to track
  sig { params(local: String, origin: String).void }
  def set_upstream_branch(local:, origin:)
    popen_git("branch", "-u", "origin/#{origin}", local)
  end

  # Gets the name of the default origin HEAD branch.
  sig { returns(T.nilable(String)) }
  def origin_branch_name
    ref = popen_git("symbolic-ref", "-q", "refs/remotes/origin/HEAD")
    return if ref.blank?

    refs_format = "refs/remotes/origin/"
    return ref.delete_prefix(refs_format) if ref.start_with?(refs_format)

    raise "Unexpected origin/HEAD ref format: #{ref}"
  end

  # Returns true if the repository's current branch matches the default origin branch.
  sig { returns(T::Boolean) }
  def default_origin_branch?
    origin_branch_name == branch_name
  end

  # Returns true if the given branch exists on origin
  sig { params(branch: String).returns(T::Boolean) }
  def origin_has_branch?(branch)
    popen_git("ls-remote", "--heads", "origin", branch).present?
  end

  sig { void }
  def set_head_origin_auto
    popen_git("remote", "set-head", "origin", "--auto")
  end
end
