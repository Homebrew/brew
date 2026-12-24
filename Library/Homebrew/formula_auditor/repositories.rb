# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_github_repository_archived
      return if formula.deprecated? || formula.disabled?

      user, repo = get_repo_data(%r{https?://github\.com/([^/]+)/([^/]+)/?.*}) if @online
      return if user.blank? || repo.nil?

      metadata = SharedAudits.github_repo_data(user, repo)
      return if metadata.nil?

      problem "GitHub repository is archived" if metadata["archived"]
    end

    sig { void }
    def audit_gitlab_repository_archived
      return if formula.deprecated? || formula.disabled?

      user, repo = get_repo_data(%r{https?://gitlab\.com/([^/]+)/([^/]+)/?.*}) if @online
      return if user.blank? || repo.nil?

      metadata = SharedAudits.gitlab_repo_data(user, repo)
      return if metadata.nil?

      problem "GitLab repository is archived" if metadata["archived"]
    end

    sig { void }
    def audit_forgejo_repository_archived
      return if formula.deprecated? || formula.disabled?

      user, repo = get_repo_data(%r{https?://codeberg\.org/([^/]+)/([^/]+)/?.*}) if @online
      return if user.blank? || repo.nil?

      metadata = SharedAudits.forgejo_repo_data(user, repo)
      return if metadata.nil?

      problem "Forgejo repository is archived since #{metadata["archived_at"]}" if metadata["archived"]
    end

    sig { void }
    def audit_github_repository
      check_repository_notability(:github)
    end

    sig { void }
    def audit_gitlab_repository
      check_repository_notability(:gitlab)
    end

    sig { void }
    def audit_bitbucket_repository
      check_repository_notability(:bitbucket)
    end

    sig { void }
    def audit_forgejo_repository
      check_repository_notability(:forgejo)
    end

    sig { params(regex: Regexp).returns(T.nilable([String, String])) }
    def get_repo_data(regex)
      return unless @core_tap
      return unless @online

      stable = formula.stable
      _, user, repo = *regex.match(stable.url) if stable
      _, user, repo = *regex.match(formula.homepage) unless user
      head = formula.head
      _, user, repo = *regex.match(head.url) if !user && head
      return if !user || !repo

      repo.delete_suffix!(".git")

      [user, repo]
    end

    private

    sig { params(service: Symbol).void }
    def check_repository_notability(service)
      return unless @new_formula

      user, repo = get_repo_data(SharedAudits::NOTABILITY_REPOSITORY_REGEXES.fetch(service))
      return if user.blank? || repo.nil?

      warning = SharedAudits.public_send(service, user, repo, self_submission: self_submission?(user))
      new_formula_problem warning if warning
    end
  end
end
