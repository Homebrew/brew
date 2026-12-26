# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      private

      sig {
        params(scope: String, github_user: String, merged_range: String, to: String, repo: T::Boolean)
          .returns(T::Array[T::Hash[String, Object]])
      }
      def search_merged_prs(scope, github_user, merged_range, to:, repo: false)
        cached_github_request(Array, "merged-at", scope, github_user, merged_range, to:) do
          if repo
            GitHub.search_issues("", is: "merged", repo: scope, author: github_user, merged: merged_range)
          else
            GitHub.search_issues("", is: "merged", user: scope, author: github_user, merged: merged_range)
          end
        rescue GitHub::API::ValidationFailedError
          raise if repo

          opoo "Couldn't search GitHub for PRs authored by #{github_user}. Their profile might be private. " \
               "Defaulting to 0."
          []
        end
      end

      sig {
        params(github_users: T::Hash[String, T.nilable(String)], repositories: T::Array[String],
               _block: T.proc.params(user: String, github_user: String, repository: String).void)
          .void
      }
      def each_maintainer_repository(github_users, repositories, &_block)
        github_users.each do |user, github_user|
          next if github_user.nil?

          repositories.each { |repository| yield user, github_user, repository }
        end
      end

      sig {
        params(results: T::Hash[String, T::Hash[Symbol, Integer]],
               _block:  T.proc.params(repository: String, counts: T::Hash[Symbol, Integer]).void)
          .void
      }
      def each_repository_below_threshold(results, &_block)
        results.each do |repository, repository_counts|
          break if lead_activity_met?(results)

          repository_total = contribution_count(repository_counts.slice(*QUALIFYING_CONTRIBUTION_TYPES))
          qualifying_total = contribution_count(total(results).slice(*QUALIFYING_CONTRIBUTION_TYPES))
          next if repository_total >= LEAD_REPOSITORY_ACTIVITY_THRESHOLD &&
                  qualifying_total >= MAINTAINER_ACTIVITY_THRESHOLD

          yield repository, repository_counts
        end
      end

      sig { params(repositories: T::Array[String], required: T::Boolean).returns(T::Hash[String, [Pathname, String]]) }
      def prepare_contribution_repositories(repositories, required:)
        require "utils/git"

        repository_refs = T.let({}, T::Hash[String, [Pathname, String]])
        repositories.each do |repository|
          repository_path, tap = repository_path_and_tap(repository)
          if repository_path && tap && !repository_path.exist?
            opoo "Repository #{repository} not yet tapped. Tapping it now..."
            tap.install(force: true)
          end
          unless repository_path&.exist?
            odie "Could not find a local Git repository for #{repository}." if required
            next
          end

          $stderr.puts "Fetching latest commits for #{repository}..."
          system_command!(Utils::Git.git,
                          args:         ["-C", repository_path, "fetch", "--quiet", "--force", "origin",
                                         "+refs/heads/*:refs/remotes/origin/*"],
                          print_stderr: false)
          system_command!(Utils::Git.git,
                          args:         ["-C", repository_path, "remote", "set-head", "origin", "--auto"],
                          print_stderr: false)

          repository_refs[repository] = [repository_path, "origin/HEAD"]
        end
        repository_refs
      end

      sig { params(readme: String, user: String, name: String).returns(T::Boolean) }
      def readme_mentions?(readme, user, name)
        readme = readme.dup.force_encoding(Encoding::UTF_8)
        readme.include?("https://github.com/#{user}") || readme.include?(name)
      end

      sig { params(repository: String).returns([T.nilable(Pathname), T.nilable(Tap)]) }
      def repository_path_and_tap(repository)
        return [HOMEBREW_REPOSITORY, nil] if repository == "Homebrew/brew"
        return [nil, nil] if repository.exclude?("/homebrew-")

        require "tap"
        tap = Tap.fetch(repository)
        return [nil, nil] if tap.user == "Homebrew" && DEPRECATED_OFFICIAL_TAPS.include?(tap.repository)

        [tap.path, tap]
      end
    end
  end
end
