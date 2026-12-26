# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class TestFormulae
      protected

      sig { returns(T.nilable(Pathname)) }
      def cached_event_json
        return unless (event_json = artifact_cache/"event.json").exist?

        event_json
      end

      sig { returns(T.nilable(T::Hash[String, T.untyped])) }
      def github_event_payload
        return if (github_event_path = ENV.fetch("GITHUB_EVENT_PATH", nil)).blank?

        JSON.parse(File.read(github_event_path))
      end

      sig { returns(T.nilable(String)) }
      def previous_github_sha
        return if tap.blank?
        return unless repository.directory?
        return unless GitHub::Actions.env_set?
        return if (payload = github_event_payload).blank?

        head_repo_owner = payload.dig("pull_request", "head", "repo", "owner", "login")
        head_from_fork = head_repo_owner != ENV.fetch("GITHUB_REPOSITORY_OWNER")
        return if head_from_fork && head_repo_owner != "BrewTestBot"

        # If we have a cached event payload, then we failed to get the artifact we wanted
        # from `GITHUB_EVENT_PATH`, so use the cached payload to check for a SHA1.
        cached_json = cached_event_json
        event_payload = JSON.parse(cached_json.read) if cached_json
        event_payload ||= payload

        event_payload.fetch("before", nil)
      end

      GRAPHQL_QUERY = <<~GRAPHQL
        query ($owner: String!, $repo: String!, $commit: GitObjectID!) {
          repository(owner: $owner, name: $repo) {
            object(oid: $commit) {
              ... on Commit {
                checkSuites(last: 100) {
                  nodes {
                    status
                    updatedAt
                    workflowRun {
                      databaseId
                      event
                      workflow {
                        name
                      }
                    }
                    checkRuns(last: 100) {
                      nodes {
                        name
                        status
                      }
                    }
                  }
                }
              }
            }
          }
        }
      GRAPHQL

      sig { params(formula: Formula, git_ref: String).returns(T::Boolean) }
      def no_diff?(formula, git_ref)
        return false unless repository.directory?

        @fetched_refs ||= T.let([], T.nilable(T::Array[String]))
        if @fetched_refs.exclude?(git_ref)
          test git.to_s, "-C", repository.to_s, "fetch", "origin", git_ref, ignore_failures: true
          @fetched_refs << git_ref if steps.fetch(-1).passed?
        end

        relative_paths = [formula.path.relative_path_from(repository).to_s]
        relative_paths.concat(formula.patchlist.grep(LocalPatch).map { |patch| patch.file.to_s })
        !!system(git.to_s, "-C", repository.to_s, "diff", "--no-ext-diff", "--quiet", git_ref, "--",
                 *relative_paths)
      end

      sig { params(formula: String, bottle_dir: Pathname).returns(T.nilable(T::Hash[String, T.untyped])) }
      def local_bottle_hash(formula, bottle_dir:)
        return unless (local_bottle_json = bottle_glob(formula, bottle_dir, ".json").first)

        JSON.parse(local_bottle_json.read)
      end

      sig { params(formula: Formula, formulae_dependents: T::Boolean).returns(T::Boolean) }
      def artifact_cache_valid?(formula, formulae_dependents: false)
        sha = if formulae_dependents
          previous_github_sha
        else
          local_bottle_hash(formula.name, bottle_dir: artifact_cache)
            &.dig(formula.name, "formula", "tap_git_revision")
        end

        return false if sha.blank?
        return false unless no_diff?(formula, sha)

        recursive_dependencies = if formulae_dependents
          formula.recursive_dependencies
        else
          formula.recursive_dependencies do |_, dep|
            next Dependable::PRUNE if dep.build? || dep.test?
          end
        end

        recursive_dependencies.all? do |dep|
          no_diff?(dep.to_formula, sha)
        end
      end
    end
  end
end
