# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/browser"
require "utils/text"

require "abstract_command"

module Homebrew
  module DevCmd
    class Release < AbstractCommand
      cmd_args do
        description <<~EOS
          Create a new draft Homebrew/brew release with the appropriate version number and release notes.

          By default, `brew release` will bump the patch version number. Pass
          `--major` or `--minor` to bump the major or minor version numbers, respectively.
          The command will fail if the previous major or minor release was made less than
          one month ago.

          Without `--force`, this command will just output the release notes without creating
          the release or triggering the workflow.

          *Note:* Requires write access to the Homebrew/brew repository.
        EOS
        switch "--major",
               description: "Create a major release."
        switch "--minor",
               description: "Create a minor release."
        switch "--force",
               description: "Actually create the release and trigger the workflow. Without this, just show " \
                            "what would be done."

        conflicts "--major", "--minor"

        named_args :none

        hide_from_man_page!
      end

      sig { void }
      def check_release_blockers
        # Keep in sync with the "Check for release blockers" step in
        # .github/workflows/release.yml.
        blocking_labels = ["release blocker"]
        blocking_labels << "major/minor release blocker" if args.major? || args.minor?
        release_blockers = blocking_labels.flat_map do |label|
          GitHub.issues(repo: "Homebrew/brew", state: "open", labels: label)
        rescue *GitHub::API::ERRORS => e
          odie "Unable to check for release blockers: #{e.message}!"
        end
        return if release_blockers.blank?

        blocker_urls = release_urls(release_blockers).uniq.join("\n")
        odie "Open issues or pull requests are blocking this release:\n#{blocker_urls}"
      end

      sig { returns(String) }
      def release_commit
        # Get the current commit SHA
        current_sha = Utils.safe_popen_read("git", "-C", HOMEBREW_REPOSITORY, "rev-parse", "origin/main").strip
        upstream_sha = begin
          GitHub::API.commit("Homebrew", "brew")["sha"].to_s
        rescue *GitHub::API::ERRORS => e
          odie "Unable to check upstream Homebrew/brew main: #{e.message}!"
        end
        if current_sha != upstream_sha
          odie "Local Homebrew/brew `origin/main` is not up-to-date with upstream `main`. " \
               "Run `brew update` before `brew release --force`."
        end

        current_sha
      end

      private

      sig {
        params(releases: T::Array[T::Hash[String, T.anything]], version: String,
               draft: T::Boolean).returns(T.nilable(String))
      }
      def release_conflict_message(releases, version, draft:)
        return if releases.empty?

        kind, action = if draft
          ["Draft", "Delete them in the web interface first"]
        else
          ["Published", "Run `brew update` instead"]
        end
        urls = release_urls(releases).join("\n")
        "#{kind} releases already exist for #{version}. #{action}:\n#{urls}"
      end

      sig { params(releases: T::Array[T::Hash[String, T.untyped]]).returns(T::Array[String]) }
      def release_urls(releases)
        releases.filter_map do |release|
          url = release["html_url"].to_s
          next if url.blank?

          "  #{Formatter.url(url)}"
        end
      end
    end

    require_relative "release/publication"
    require_relative "release/workflow"
  end
end
