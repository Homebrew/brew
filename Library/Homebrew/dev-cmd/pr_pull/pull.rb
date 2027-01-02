# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrPull
      sig { params(arg: String, tap: Tap).void }
      def pull_request!(arg, tap)
        arg = "#{tap.default_remote}/pull/#{arg}" if arg.to_i.positive?
        url_match = arg.match HOMEBREW_PULL_OR_COMMIT_URL_REGEX
        _, user, repo, pr = *url_match
        odie "Not a GitHub pull request: #{arg}" if !user || !repo || !pr

        git_repo = tap.git_repository
        warn_if_not_on_origin_branch(git_repo)

        pr_labels = GitHub.pull_request_labels(user, repo, pr)
        if pr_labels.include?("autosquash") && !args.autosquash?
          opoo "Pull request is labelled `autosquash`: do you need to pass `--autosquash`?"
        end

        pull_request_commits = nil
        head_sha = if (head_sha_arg = args.head_sha.presence)
          head_sha_arg = head_sha_arg.downcase
          ohai "Pull request ##{pr} expected head SHA: #{head_sha_arg}"
          head_sha_arg
        else
          pull_request_commits = check_pull_request_head_sha!(user, repo, pr)
          pull_request_commits.fetch(-1)
        end
        pr_check_conflicts("#{user}/#{repo}", pr)

        ohai "Fetching #{tap} pull request ##{pr}"
        dir = Dir.mktmpdir("pr-pull-#{pr}-", HOMEBREW_TEMP)
        begin
          cd dir do
            original_commit = original_commit_for_pull(tap)

            unless args.no_commit?
              unless args.no_cherry_pick?
                replayed_onto = original_commit
                cherry_pick_pr!(user, repo, pr, path:    tap.path,
                                                commits: pull_request_commits, head_sha:)
              end
              if args.autosquash? && !args.dry_run?
                autosquash!(original_commit, tap:, cherry_picked: !args.no_cherry_pick?, replayed_onto:,
                            verbose: args.verbose?, resolve: args.resolve?, reason: args.message)
              end
              signoff!(git_repo, pull_request: pr, dry_run: args.dry_run?) unless args.clean?
            end

            unless formulae_need_bottles?(tap, original_commit, pr_labels)
              ohai "Skipping artifacts for ##{pr} as the formulae don't need bottles"
              next
            end

            download_artifacts!(user, repo, pr, head_sha:)
          end
        ensure
          cleanup_bottle_dir(dir)
        end
      end

      sig { params(user: String, repo: String, pull_request: String, head_sha: String).void }
      def download_artifacts!(user, repo, pull_request, head_sha:)
        workflows = args.workflows.presence || ["tests.yml"]
        artifact_pattern = args.artifact_pattern || "bottles{,_*}"
        workflows.each do |workflow|
          workflow_run = GitHub.get_workflow_run(
            user, repo, pull_request, workflow_id: workflow, artifact_pattern:, head_sha:
          )
          if args.ignore_missing_artifacts.present? &&
             args.ignore_missing_artifacts&.include?(workflow) &&
             workflow_run.first.blank?
            # Ignore that workflow as it was not executed and we specified
            # that we could skip it.
            ohai "Ignoring workflow #{workflow} as requested by `--ignore-missing-artifacts`"
            next
          end

          ohai "Downloading bottles for workflow: #{workflow}"

          urls = GitHub.get_artifact_urls(workflow_run)
          urls.each { |url| GitHub.download_artifact(url, pull_request) }
        end

        upload_artifacts
      end

      private

      sig { params(tap: Tap).returns(String) }
      def original_commit_for_pull(tap)
        # Each replay moves the branch, so only use the workflow's commit when nothing is replayed.
        original_commit = ENV.fetch("GITHUB_SHA", nil) if args.no_cherry_pick? || args.no_commit?
        original_commit ||= tap.git_repository.head_ref || odie("Failed to get current branch head")
        if args.no_cherry_pick?
          original_commit = Utils.safe_popen_read("git", "-C", tap.path, "merge-base", "origin/HEAD",
                                                  original_commit).strip
        end
        odebug "Pull request merge-base: #{original_commit}"

        original_commit
      end

      sig { void }
      def upload_artifacts
        return if args.no_upload?

        upload_args = ["pr-upload"]
        upload_args << "--debug" if args.debug?
        upload_args << "--verbose" if args.verbose?
        upload_args << "--no-commit" if args.no_commit?
        upload_args << "--dry-run" if args.dry_run?
        upload_args << "--keep-old" if args.keep_old?
        upload_args << "--warn-on-upload-failure" if args.warn_on_upload_failure?
        upload_args << "--root-url=#{args.root_url}" if args.root_url
        upload_args << "--root-url-using=#{args.root_url_using}" if args.root_url_using
        Utils::BrewCommand.run!(*upload_args)
      end

      sig { params(git_repo: GitRepository).void }
      def warn_if_not_on_origin_branch(git_repo)
        if git_repo.default_origin_branch? || args.branch_okay? || args.no_commit? || args.no_cherry_pick?
          return
        end

        origin_branch_name = git_repo.origin_branch_name
        opoo "Current branch is #{git_repo.branch_name}: do you need to pull inside #{origin_branch_name}?"
      end

      sig { params(dir: String).void }
      def cleanup_bottle_dir(dir)
        # A pull request whose formulae need no bottles, such as one for casks only, has none to keep.
        if args.retain_bottle_dir? && GitHub::Actions.env_set? && Pathname(dir).glob("*.bottle.json").any?
          ohai "Bottle files retained at:", dir
          File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |f|
            f.puts "bottle_path=#{dir}"
          end
        else
          FileUtils.remove_entry dir
        end
      end
    end
  end
end
