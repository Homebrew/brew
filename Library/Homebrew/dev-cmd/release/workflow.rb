# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Release
      # Wait for the dispatched release workflow and return its conclusion.
      sig { params(release_workflow: String, current_sha: String, dispatch_time: Time).returns(T.nilable(String)) }
      def wait_for_release_workflow(release_workflow, current_sha, dispatch_time)
        # Not actually useless, needed for Sorbet.
        # rubocop:disable Lint/UselessAssignment
        e = T.let(nil, T.nilable(Exception))
        # rubocop:enable Lint/UselessAssignment

        # Poll for workflow completion
        initial_sleep_time = 15
        sleep_time = 5
        max_attempts = 180 # 15 minutes (5 seconds * 180 attempts)
        attempt = 0
        run_conclusion = T.let(nil, T.nilable(String))

        while attempt < max_attempts
          sleep attempt.zero? ? initial_sleep_time : sleep_time
          attempt += 1

          # Check workflow runs for the commit SHA
          begin
            runs_url = "#{GitHub::API_URL}/repos/Homebrew/brew/actions/workflows/#{release_workflow}/runs"
            response = GitHub::API.open_rest("#{runs_url}?event=workflow_dispatch&per_page=5")
            # GitHub reports `created_at` in whole seconds.
            run = response["workflow_runs"]&.find do |r|
              r["head_sha"] == current_sha && Time.parse(r["created_at"]) >= dispatch_time.floor
            end

            if run
              if run["status"] == "completed"
                run_conclusion = run["conclusion"]
                puts if attempt > 1
                break
              end

              if attempt == 1
                puts "This will take a few minutes. You can monitor progress at:"
                puts "  #{Formatter.url(run["html_url"])}"
                print "Waiting for workflow to complete..."
              else
                print "."
              end
            else
              puts
              odie "Unable to find workflow for commit: #{current_sha}!"
            end
          rescue *GitHub::API::ERRORS => e
            puts
            odie "Unable to check workflow status: #{e.message}!"
          end
        end

        run_conclusion
      end

      sig { params(name: String).returns(T::Array[T::Hash[String, T.untyped]]) }
      def matching_releases(name)
        releases_url = "#{GitHub::API_URL}/repos/Homebrew/brew/releases?per_page=#{GitHub::MAX_PER_PAGE}"
        response = GitHub::API.open_rest(releases_url,
                                         request_method: :GET,
                                         scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES)
        releases = T.cast(response, T::Array[T::Hash[String, T.untyped]])
        releases.select do |release|
          release_name = release["name"].to_s
          release_name = release.fetch("tag_name", "").to_s if release_name.blank?
          release_name == name
        end
      end

      sig { params(name: String).returns(T.nilable(T::Hash[String, T.untyped])) }
      def latest_matching_release(name)
        matching_releases(name).max_by do |release|
          Time.parse(release.fetch("created_at", ""))
        rescue ArgumentError, TypeError
          Time.at(0)
        end
      end
    end
  end
end
