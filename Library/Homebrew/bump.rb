# typed: strict
# frozen_string_literal: true

require "system_command"
require "tap"
require "utils/formatter"
require "utils/git"
require "utils/github"
require "utils/output"
require "utils/popen"
require "bump/commits"
require "bump/pull_request"

module Homebrew
  # @api internal
  module Bump
    extend SystemCommand::Mixin
    extend Utils::Output::Mixin

    sig { params(formula: Formula, message: String, dry_run: T::Boolean).void }
    def self.commit_stanza_bump(formula, message, dry_run:)
      args = ["commit", "--no-edit", "--verbose", "--message=#{message}", "--", formula.path]
      return ohai "git #{args.join(" ")}" if dry_run

      formula.path.parent.cd { SystemCommand.safe_system "git", args: }
    end

    class Commit < T::Struct
      const :sourcefile_path, Pathname
      const :old_contents, String
      const :commit_message, String
      const :additional_files, T::Array[Pathname], default: []
    end

    class BumpInfo < T::Struct
      const :package_tap, Tap
      const :branch_name, String
      const :pr_title, String
      const :pr_message, String
      const :commits, T::Array[Commit]
    end

    # Formulae or casks selected in a manual autobump run, including aliases.
    sig { params(tap: Tap, casks: T::Boolean).returns(T::Array[String]) }
    private_class_method def self.requested_packages(tap, casks:)
      require "shellwords"

      input = JSON.parse(File.read(ENV.fetch("GITHUB_EVENT_PATH"))).dig("inputs", casks ? "casks" : "formulae").to_s
      Shellwords.split(input).map do |arg|
        name = arg.sub(%r{\A#{Regexp.escape(tap.name)}/}i, "")
        raise ArgumentError, "Expected a #{tap.name} name." unless name.match?(/\A[a-z0-9][a-z0-9+._@-]*\z/)

        name
      end
    end

    sig { params(tap: Tap, name: String, type: String).void }
    def self.check_not_autobumped!(tap, name, type:)
      return if tap.allow_bump?(name)

      odie <<~EOS
        BrewTestBot opens version update pull requests for #{name} automatically.
        To submit a manual update, choose a #{type} excluded from autobump, such as
        one with `no_autobump!` or a `livecheck` block that uses `skip`.
      EOS
    end

    # Reuse a matching signed push from an earlier attempt or replace a branch pushed without a pull request.
    sig { params(tap: Tap).void }
    def self.sign_pr(tap)
      outputs = ["push=true"]
      tap.path.cd do
        branch = Utils.safe_popen_read("git", "branch", "--show-current").chomp
        odie "Expected a bump branch." unless branch.start_with?("bump-")
        base = ENV.fetch("GITHUB_SHA")
        ref = "refs/heads/#{branch}"
        sign = tap.official? || Utils.popen_read("git", "config", "--get", "user.signingkey").present?
        if Utils.safe_popen_read("git", "ls-remote", "--refs", "origin", ref).present?
          SystemCommand.safe_system "git", "fetch", "origin", ref
          local, remote = %w[HEAD FETCH_HEAD].map do |head|
            Utils.safe_popen_read("git", "log", "--format=%T %s", "#{base}..#{head}")
          end
          commits = Utils.safe_popen_read("git", "rev-list", "#{base}..FETCH_HEAD").lines(chomp: true)
          if SystemCommand.quiet_system("git", "merge-base", "--is-ancestor", base, "FETCH_HEAD") &&
             local.present? && remote == local &&
             (!sign || SystemCommand.quiet_system("git", "verify-commit", *commits))
            return
          end

          odie "A pull request already uses #{branch}." if pull_request_for_branch?(tap, branch)

          opoo "Replacing #{branch}, which was pushed without a pull request."
          outputs << "force=true"
        end
        if sign
          Utils::Git.set_name_email!(author: false)
          SystemCommand.safe_system "git", "rebase", "--force-rebase", "--gpg-sign", base
        end
        File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |io| io.puts(*outputs) }
      end
    end

    sig { params(aliases: T::Array[String], new_formula_version: Version).returns(T.nilable(T::Array[String])) }
    def self.alias_update_pair(aliases, new_formula_version)
      versioned_alias = aliases.grep(/^.*@\d+(\.\d+)?$/).first
      return if versioned_alias.nil?

      name, old_alias_version = versioned_alias.split("@")
      return if old_alias_version.blank?

      new_alias_regex = if old_alias_version.split(".").length == 1
        /^\d+/
      else
        /^\d+\.\d+/
      end
      new_alias_version, = *new_formula_version.to_s.match(new_alias_regex)
      return if new_alias_version.blank?
      return if Version.new(new_alias_version) <= Version.new(old_alias_version)

      [versioned_alias, "#{name}@#{new_alias_version}"]
    end

    sig { params(remote: String, token: T.nilable(String)).returns(T::Array[String]) }
    private_class_method def self.git_credential_args(remote, token:)
      return [] unless token
      raise ArgumentError, "Remove the GitHub API token from the fetch or push URL." if remote.include?(token)

      uri = Utils::Git.github_https_uri(remote)
      return [] if !uri || uri.userinfo

      path = uri.path
      # Scope the helper to the repository. An equals sign would terminate the Git config key.
      return [] unless %r{\A/[^/=]+/[^/=]+/?\z}.match?(path)

      helper = "credential.https://github.com#{path}.helper"
      ["-c", "#{helper}=", "-c", <<~SH.chomp]
        #{helper}=!credentials() {
          test "$1" != get || printf '%s\\n' username=x-access-token "password=$HOMEBREW_GITHUB_API_TOKEN"
        }; credentials
      SH
    end

    # The configured push URL can contain credentials.
    sig { params(url: T.nilable(String)).returns(String) }
    def self.redacted_url(url)
      Formatter.redact_secrets(url.to_s, [GitHub::API.credentials].compact)
    end

    sig { params(tap_remote_repo: String, org: T.nilable(String)).returns([String, String]) }
    private_class_method def self.forked_repo_info!(tap_remote_repo, org: nil)
      response = GitHub.create_fork(tap_remote_repo, org:)
      # GitHub API responds immediately but fork takes a few seconds to be ready.
      sleep 1 until GitHub.fork_exists?(response.fetch("full_name"), org:)
      remote_url = if SystemCommand.quiet_system("git", "config", "--local", "--get-regexp", "remote..*.url",
                                                 "git@github.com:.*")
        response.fetch("ssh_url")
      else
        response.fetch("clone_url")
      end
      username = response.fetch("owner").fetch("login")
      [remote_url, username]
    end
  end
end
