# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bump
    sig { params(command: String, user_message: T.nilable(String)).returns(String) }
    def self.pr_message(command, user_message:)
      pr_message = ""
      if user_message.present?
        pr_message += <<~EOS
          #{user_message}

          ---

        EOS
      end
      pr_message += "Created with `brew #{command}`."
      pr_message
    end

    sig { params(info: BumpInfo, dry_run: T::Boolean, no_fork: T::Boolean, fork_org: T.nilable(String), commit: T::Boolean).returns(T.nilable(String)) }
    def self.create_pr(info, dry_run: false, no_fork: false, fork_org: nil, commit: false)
      tap = info.package_tap
      branch = info.branch_name
      pr_message = info.pr_message
      pr_title = info.pr_title
      commits = info.commits

      tap_remote_repo = tap.remote_repository
      raise ArgumentError, "The tap #{tap.name} does not have a remote repository!" unless tap_remote_repo

      remote_branch = tap.git_repository.origin_branch_name
      raise "The tap #{tap.name} does not have a default branch!" if remote_branch.blank?

      remote_url = T.let(nil, T.nilable(String))
      username = T.let(nil, T.nilable(String))
      token = Homebrew::EnvConfig.github_api_token.presence
      push_credentials = T.let([], T::Array[String])

      tap.path.cd do
        remote_url, username = pr_push_target(tap, tap_remote_repo, commits, fork_org, no_fork:)

        next if dry_run

        unless commit
          push_credentials = git_credential_args(remote_url, token:)
          if tap.git_repository.shallow?
            fetch_url = Utils.safe_popen_read("git", "remote", "get-url", "origin").chomp
            SystemCommand.safe_system "git", *git_credential_args(fetch_url, token:), "fetch", "--unshallow", "origin"
          end
          SystemCommand.safe_system "git", "checkout", "--no-track", "-b", branch,
                                    "origin/#{remote_branch}"
        end
        Utils::Git.set_name_email!
      end

      commits.each do |commit|
        sourcefile_path = commit.sourcefile_path
        commit_message = commit.commit_message

        sourcefile_path.parent.cd do
          changed_files = [sourcefile_path, *commit.additional_files]

          if dry_run
            ohai "git checkout --no-track -b #{branch} origin/#{remote_branch}"
            ohai "git fetch --unshallow origin" if tap.git_repository.shallow?
            ohai "git add #{changed_files.join(" ")}"
            ohai "git commit --no-edit --verbose --message='#{commit_message}' " \
                 "-- #{changed_files.join(" ")}"
            ohai "git push --set-upstream #{redacted_url(remote_url)} #{branch}:#{branch}"
            ohai "git checkout --quiet -"
            ohai "create pull request with GitHub API (base branch: #{remote_branch})"
          else
            commit_files(changed_files, commit_message)
          end
        end
      end

      return if commit || dry_run
      return unless remote_url

      tap.path.cd do
        system_command!("git", args: [*push_credentials, "push", "--set-upstream", remote_url, "#{branch}:#{branch}"],
                               secrets: [token].compact, print_stdout: true)
        SystemCommand.safe_system "git", "checkout", "--quiet", "-"

        begin
          return GitHub.create_pull_request(tap_remote_repo, pr_title,
                                            "#{username}:#{branch}", remote_branch, pr_message)["html_url"]
        rescue *GitHub::API::ERRORS => e
          restore_files(commits)
          odie "Unable to open pull request for #{tap_remote_repo}: #{e.message}!"
        end
      end
    end

    sig {
      params(tap: Tap, tap_remote_repo: String, commits: T::Array[Commit], fork_org: T.nilable(String),
             no_fork: T::Boolean)
        .returns([String, String])
    }
    private_class_method def self.pr_push_target(tap, tap_remote_repo, commits, fork_org, no_fork:)
      if no_fork
        remote_url = Utils.popen_read("git", "remote", "get-url", "--push", "origin").chomp
        [remote_url, tap.user]
      else
        begin
          forked_repo_info!(tap_remote_repo, org: fork_org)
        rescue *GitHub::API::ERRORS => e
          restore_files(commits)
          odie "Unable to fork: #{e.message}!"
        end
      end
    end

    sig { params(commits: T::Array[Commit]).void }
    private_class_method def self.restore_files(commits)
      commits.each do |commit|
        commit.sourcefile_path.atomic_write(commit.old_contents)
      end
    end

    # Whether the tap has a pull request from this branch, open or closed.
    sig { params(tap: Tap, branch: String).returns(T::Boolean) }
    private_class_method def self.pull_request_for_branch?(tap, branch)
      odie "Cannot check pull requests as `$HOMEBREW_NO_GITHUB_API` is set!" if Homebrew::EnvConfig.no_github_api?

      url = GitHub.url_to("repos", tap.full_name, "pulls")
      url.query = URI.encode_www_form(head: "#{tap.user}:#{branch}", state: "all")
      GitHub::API.open_rest(url).present?
    end
  end
end
