# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Source
      sig { params(url: String).returns(T.nilable(String)) }
      def github_repo_url(url)
        regex = %r{
          https?://github\.com/
          (?<user>[\w.-]+)/
          (?<repo>[\w.-]+)
          (?:/.*)?
        }x
        match = url.match(regex)
        return unless match

        user = match[:user]
        repo = match[:repo]&.delete_suffix(".git")
        "https://github.com/#{user}/#{repo}"
      end

      sig { params(url: String).returns(T.nilable(String)) }
      def gitlab_repo_url(url)
        regex = %r{
          https?://gitlab\.com/
          (?<path>(?:[\w.-]+/)*?[\w.-]+)
          (?:/-/|\.git|/archive/)
        }x
        match = url.match(regex)
        return unless match

        path = match[:path]&.delete_suffix(".git")
        "https://gitlab.com/#{path}"
      end

      sig { params(url: String).returns(T.nilable(String)) }
      def bitbucket_repo_url(url)
        regex = %r{
          https?://bitbucket\.org/
          (?<user>[\w.-]+)/
          (?<repo>[\w.-]+)
          (?:/.*)?
        }x
        match = url.match(regex)
        return unless match

        user = match[:user]
        repo = match[:repo]&.delete_suffix(".git")
        "https://bitbucket.org/#{user}/#{repo}"
      end

      sig { params(url: String).returns(T.nilable(String)) }
      def codeberg_repo_url(url)
        regex = %r{
          https?://codeberg\.org/
          (?<user>[\w.-]+)/
          (?<repo>[\w.-]+)
          (?:/.*)?
        }x
        match = url.match(regex)
        return unless match

        user = match[:user]
        repo = match[:repo]&.delete_suffix(".git")
        "https://codeberg.org/#{user}/#{repo}"
      end

      sig { params(url: String).returns(T.nilable(String)) }
      def sourcehut_repo_url(url)
        regex = %r{
          https?://(?:git\.)?sr\.ht/
          ~(?<user>[\w.-]+)/
          (?<repo>[\w.-]+)
          (?:/.*)?
        }x
        match = url.match(regex)
        return unless match

        user = match[:user]
        repo = match[:repo]&.delete_suffix(".git")
        "https://sr.ht/~#{user}/#{repo}"
      end
    end
  end
end
