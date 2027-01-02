# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class TestFormulae
      sig { params(artifact_pattern: String, dry_run: T::Boolean).void }
      def download_artifacts_from_previous_run!(artifact_pattern, dry_run:)
        return if dry_run
        return if GitHub::API.credentials_type == :none
        return if (sha = previous_github_sha).blank?

        pull_number = github_event_payload&.dig("pull_request", "number")
        return if pull_number.blank?

        github_repository = ENV.fetch("GITHUB_REPOSITORY")
        parts = github_repository.split("/")
        raise "github_repository #{github_repository} is invalid" if parts.length < 2

        owner = parts.fetch(0)
        repo = parts.fetch(1)
        pr_labels = GitHub.pull_request_labels(owner, repo, pull_number)
        # Also disable bottle cache for PRs modifying workflows to avoid cache poisoning.
        return if pr_labels.intersect?(%w[CI-no-bottle-cache workflows])

        variables = {
          owner:,
          repo:,
          commit: sha,
        }

        response = GitHub::API.open_graphql(GRAPHQL_QUERY, variables:)
        check_suite_nodes = response.dig("repository", "object", "checkSuites", "nodes")
        return if check_suite_nodes.blank?

        wanted_artifacts = artifact_metadata(check_suite_nodes, github_repository,
                                             event_name: "pull_request", workflow_name: "CI",
                                             check_run_name: "conclusion", artifact_pattern:)
        wanted_artifacts_pattern = artifact_pattern
        if wanted_artifacts.empty?
          # If we didn't find the artifacts that we wanted, fall back to the `event_payload` artifact.
          wanted_artifacts_pattern = "event_payload"
          wanted_artifacts = artifact_metadata(check_suite_nodes, github_repository,
                                               event_name: "pull_request_target", workflow_name: "Triage tasks",
                                               check_run_name: "upload-metadata",
                                               artifact_pattern: wanted_artifacts_pattern)
        end
        return if wanted_artifacts.empty?

        if (attempted_artifact = wanted_artifacts.find do |artifact|
              @downloaded_artifacts.fetch(sha, []).include?(artifact.fetch("name"))
            end)
          opoo "Already tried #{attempted_artifact.fetch("name")} from #{sha}, giving up"
          return
        end

        download_cached_artifacts(sha, wanted_artifacts, wanted_artifacts_pattern)

        return if wanted_artifacts_pattern == artifact_pattern

        # If we made it here, then we downloaded an `event_payload` artifact.
        # We can now use this `event_payload` artifact to attempt to download the artifact we wanted.
        download_artifacts_from_previous_run!(artifact_pattern, dry_run:)
      rescue GitHub::API::AuthenticationFailedError => e
        opoo e
      end

      protected

      sig {
        params(
          check_suite_nodes: T::Array[T::Hash[String, T.untyped]],
          repo:              String,
          event_name:        String,
          workflow_name:     String,
          check_run_name:    String,
          artifact_pattern:  String,
        ).returns(T::Array[T::Hash[String, T.untyped]])
      }
      def artifact_metadata(check_suite_nodes, repo, event_name:, workflow_name:, check_run_name:, artifact_pattern:)
        candidate_nodes = check_suite_nodes.select do |node|
          next false if node.fetch("status") != "COMPLETED"

          workflow_run = node.fetch("workflowRun")
          next false if workflow_run.blank?
          next false if workflow_run.fetch("event") != event_name
          next false if workflow_run.dig("workflow", "name") != workflow_name

          check_run_nodes = node.dig("checkRuns", "nodes")
          next false if check_run_nodes.blank?

          check_run_nodes.any? do |check_run_node|
            check_run_node.fetch("name") == check_run_name && check_run_node.fetch("status") == "COMPLETED"
          end
        end
        return [] if candidate_nodes.blank?

        run_id = candidate_nodes.max_by { |node| Time.parse(node.fetch("updatedAt")) }
                                &.dig("workflowRun", "databaseId")
        return [] if run_id.blank?

        url = GitHub.url_to("repos", repo, "actions", "runs", run_id, "artifacts")
        response = GitHub::API.open_rest(url)
        return [] if response.fetch("total_count").zero?

        artifacts = response.fetch("artifacts")
        artifacts.select do |artifact|
          File.fnmatch?(artifact_pattern, artifact.fetch("name"), File::FNM_EXTGLOB)
        end
      end

      sig { returns(String) }
      def previous_run_artifact_specifier
        raise NotImplementedError, "#{self.class} must implement previous_run_artifact_specifier in extend/os."
      end

      private

      sig {
        params(sha: String, wanted_artifacts: T::Array[T::Hash[String, T.untyped]],
               wanted_artifacts_pattern: String)
          .void
      }
      def download_cached_artifacts(sha, wanted_artifacts, wanted_artifacts_pattern)
        cached_event_json&.unlink if File.fnmatch?(wanted_artifacts_pattern, "event_payload", File::FNM_EXTGLOB)

        require "utils/github/artifacts"

        ohai "Downloading artifacts matching pattern #{wanted_artifacts_pattern} from #{sha}"
        artifact_cache.mkpath
        artifact_cache.cd do
          wanted_artifacts.each do |artifact|
            name = artifact.fetch("name")
            ohai "Downloading artifact #{name} from #{sha}"
            (@downloaded_artifacts[sha] ||= []) << name

            download_url = artifact.fetch("archive_download_url")
            artifact_id = artifact.fetch("id")
            GitHub.download_artifact(download_url, artifact_id.to_s)
          end
        end
      end
    end
  end
end
